const crypto = require("crypto");

const GRAPH_ROOT = "https://graph.microsoft.com/v1.0";
// Graph rejects REST requests over 4 MB, so larger attachment sets are added to a
// draft one file at a time (each file stays under Graph's 3 MB inline limit).
const INLINE_ATTACHMENT_BYTES = Math.floor(2.5 * 1024 * 1024);

function attachmentBytes(attachments) {
  return attachments.reduce((sum, item) => sum + Buffer.byteLength(item.contentBase64 || "", "base64"), 0);
}

function required(value, name) {
  if (!value) throw new Error(`${name} is not configured`);
  return value;
}

function base64Url(buffer) {
  return buffer.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest();
}

function encryptionKey(value) {
  const decoded = Buffer.from(required(value, "MICROSOFT_TOKEN_ENCRYPTION_KEY"), "base64");
  if (decoded.length !== 32) throw new Error("MICROSOFT_TOKEN_ENCRYPTION_KEY must be a base64-encoded 32-byte key");
  return decoded;
}

function encryptJson(value, keyValue) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", encryptionKey(keyValue), iv);
  const ciphertext = Buffer.concat([cipher.update(JSON.stringify(value), "utf8"), cipher.final()]);
  return {version: 1, iv: iv.toString("base64"), tag: cipher.getAuthTag().toString("base64"), ciphertext: ciphertext.toString("base64")};
}

function decryptJson(value, keyValue) {
  if (!value || value.version !== 1) throw new Error("Unsupported encrypted token format");
  const decipher = crypto.createDecipheriv("aes-256-gcm", encryptionKey(keyValue), Buffer.from(value.iv, "base64"));
  decipher.setAuthTag(Buffer.from(value.tag, "base64"));
  return JSON.parse(Buffer.concat([decipher.update(Buffer.from(value.ciphertext, "base64")), decipher.final()]).toString("utf8"));
}

class MicrosoftGraphService {
  constructor({db, fetchImpl = fetch, now = () => Date.now(), config = process.env}) {
    this.db = db;
    this.fetch = fetchImpl;
    this.now = now;
    this.clientId = config.MICROSOFT_CLIENT_ID || "25210be3-7c29-4a84-843d-06453b4949e4";
    this.tenantId = config.MICROSOFT_TENANT_ID || "01aaa803-0b30-46bb-9442-ec0a27d7f03e";
    this.redirectUri = config.MICROSOFT_REDIRECT_URI || "https://erp.memcoin.com/api/auth/microsoft/callback";
    this.sender = (config.MICROSOFT_SENDER || "memcosarfaraz@memcoin.com").toLowerCase();
    this.clientSecret = config.MICROSOFT_CLIENT_SECRET;
    this.encryptionKey = config.MICROSOFT_TOKEN_ENCRYPTION_KEY;
    this.allowExternal = config.MICROSOFT_EMAIL_ALLOW_EXTERNAL === "true";
    this.internalTestRecipient = (config.MICROSOFT_INTERNAL_TEST_RECIPIENT || this.sender).toLowerCase();
    this.reminderCompanyId = config.QUOTATION_REMINDERS_ENABLED === "true" ? config.MEMCO_COMPANY_ID : null;
  }

  get authority() {
    return `https://login.microsoftonline.com/${encodeURIComponent(this.tenantId)}/oauth2/v2.0`;
  }

  scopes(companyId) {
    return "openid profile User.Read Mail.Send offline_access" +
      (companyId === this.reminderCompanyId ? " Mail.ReadWrite" : "");
  }

  configurationIssues() {
    const issues = [];
    if (!this.clientSecret) issues.push("MICROSOFT_CLIENT_SECRET");
    try {
      encryptionKey(this.encryptionKey);
    } catch (_) {
      issues.push("MICROSOFT_TOKEN_ENCRYPTION_KEY");
    }
    return issues;
  }

  stateRef(stateHash) {
    return this.db.collection("server_secrets").doc("microsoft_oauth").collection("states").doc(stateHash);
  }

  connectionRef(companyId) {
    return this.db.collection("server_secrets").doc("microsoft_oauth").collection("connections").doc(companyId);
  }

  async createAuthorization({uid, companyId}) {
    const issues = this.configurationIssues();
    if (issues.length) {
      throw Object.assign(new Error(`Microsoft email configuration is incomplete: ${issues.join(", ")}`), {code: "EMAIL_NOT_CONFIGURED"});
    }
    required(this.clientSecret, "MICROSOFT_CLIENT_SECRET");
    const state = base64Url(crypto.randomBytes(32));
    const verifier = base64Url(crypto.randomBytes(64));
    const stateHash = base64Url(sha256(state));
    await this.stateRef(stateHash).set({
      uid,
      companyId,
      verifier: encryptJson({value: verifier}, this.encryptionKey),
      createdAt: new Date(this.now()),
      expiresAt: new Date(this.now() + 10 * 60 * 1000),
      used: false,
    });
    const params = new URLSearchParams({
      client_id: this.clientId,
      response_type: "code",
      redirect_uri: this.redirectUri,
      response_mode: "query",
      scope: this.scopes(companyId),
      state,
      code_challenge: base64Url(sha256(verifier)),
      code_challenge_method: "S256",
      prompt: "select_account",
    });
    return {authorizationUrl: `${this.authority}/authorize?${params}`, expiresIn: 600};
  }

  async exchangeCallback({code, state}) {
    if (!code || !state) throw new Error("Microsoft authorization code and state are required");
    const ref = this.stateRef(base64Url(sha256(state)));
    const snapshot = await ref.get();
    if (!snapshot.exists) throw new Error("OAuth state is invalid or has expired");
    const pending = snapshot.data();
    if (pending.used || new Date(pending.expiresAt.toDate ? pending.expiresAt.toDate() : pending.expiresAt).getTime() < this.now()) {
      throw new Error("OAuth state is invalid or has expired");
    }
    await ref.update({used: true, usedAt: new Date(this.now())});
    const verifier = decryptJson(pending.verifier, this.encryptionKey).value;
    const tokens = await this.tokenRequest({
      grant_type: "authorization_code",
      client_id: this.clientId,
      client_secret: required(this.clientSecret, "MICROSOFT_CLIENT_SECRET"),
      redirect_uri: this.redirectUri,
      code,
      code_verifier: verifier,
      scope: this.scopes(pending.companyId),
    });
    const grantedScopes = String(tokens.scope || "").toLowerCase().split(/\s+/);
    if (!grantedScopes.includes("mail.send")) throw new Error("Microsoft did not grant delegated Mail.Send permission");
    if (pending.companyId === this.reminderCompanyId && !grantedScopes.includes("mail.readwrite")) {
      throw new Error("Microsoft did not grant delegated Mail.ReadWrite for threaded quotation reminders");
    }
    const profile = await this.graphRequest("/me?$select=mail,userPrincipalName", tokens.access_token);
    const connectedMailbox = String(profile.mail || profile.userPrincipalName || "").toLowerCase();
    if (connectedMailbox !== this.sender) throw new Error(`Only ${this.sender} may be connected`);
    await this.connectionRef(pending.companyId).set({
      mailbox: connectedMailbox,
      uid: pending.uid,
      status: "connected",
      requiresReconnect: false,
      tokens: encryptJson(tokens, this.encryptionKey),
      accessTokenExpiresAt: new Date(this.now() + Number(tokens.expires_in || 3600) * 1000),
      connectedAt: new Date(this.now()),
      updatedAt: new Date(this.now()),
    }, {merge: true});
    await ref.delete();
    return {companyId: pending.companyId, mailbox: connectedMailbox};
  }

  async tokenRequest(values) {
    const response = await this.fetch(`${this.authority}/token`, {
      method: "POST",
      headers: {"Content-Type": "application/x-www-form-urlencoded"},
      body: new URLSearchParams(values),
    });
    const body = await response.json();
    if (!response.ok || !body.access_token) throw new Error(body.error_description || body.error || "Microsoft token request failed");
    return body;
  }

  async getAccessToken(companyId) {
    const ref = this.connectionRef(companyId);
    const snapshot = await ref.get();
    if (!snapshot.exists) throw Object.assign(new Error("Microsoft Outlook is not connected"), {code: "RECONNECT_REQUIRED"});
    const connection = snapshot.data();
    if (connection.requiresReconnect) throw Object.assign(new Error("Microsoft Outlook must be reconnected"), {code: "RECONNECT_REQUIRED"});
    if (String(connection.mailbox || "").toLowerCase() !== this.sender) {
      throw Object.assign(new Error(`Only ${this.sender} may send ERP email`), {code: "RECONNECT_REQUIRED"});
    }
    const tokens = decryptJson(connection.tokens, this.encryptionKey);
    const expiresAt = new Date(connection.accessTokenExpiresAt.toDate ? connection.accessTokenExpiresAt.toDate() : connection.accessTokenExpiresAt).getTime();
    if (expiresAt > this.now() + 120000) return tokens.access_token;
    try {
      const refreshed = await this.tokenRequest({
        grant_type: "refresh_token",
        client_id: this.clientId,
        client_secret: required(this.clientSecret, "MICROSOFT_CLIENT_SECRET"),
        redirect_uri: this.redirectUri,
        refresh_token: required(tokens.refresh_token, "Microsoft refresh token"),
        scope: tokens.scope || this.scopes(companyId),
      });
      const merged = {...tokens, ...refreshed, refresh_token: refreshed.refresh_token || tokens.refresh_token};
      await ref.set({tokens: encryptJson(merged, this.encryptionKey), accessTokenExpiresAt: new Date(this.now() + Number(merged.expires_in || 3600) * 1000), updatedAt: new Date(this.now()), requiresReconnect: false}, {merge: true});
      return merged.access_token;
    } catch (error) {
      await ref.set({requiresReconnect: true, status: "reconnect_required", lastError: String(error), updatedAt: new Date(this.now())}, {merge: true});
      throw Object.assign(new Error("Microsoft authorization expired; reconnect Outlook"), {code: "RECONNECT_REQUIRED"});
    }
  }

  async graphRequest(path, accessToken, options = {}) {
    const response = await this.fetch(`${GRAPH_ROOT}${path}`, {
      ...options,
      headers: {Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json", ...(options.headers || {})},
    });
    if (response.status === 202 || response.status === 204) return null;
    const text = await response.text();
    const body = text ? JSON.parse(text) : null;
    if (!response.ok) throw Object.assign(new Error(body?.error?.message || `Microsoft Graph request failed (${response.status})`), {status: 502, graphStatus: response.status});
    return body;
  }

  validateRecipients(mail, internalOnly = !this.allowExternal) {
    const addresses = [mail.to, mail.cc, mail.bcc].filter(Boolean).flatMap((value) => String(value).split(/[;,]/)).map((value) => value.trim().toLowerCase()).filter(Boolean);
    if (!addresses.length) throw Object.assign(new Error("At least one recipient is required"), {status: 400});
    if (internalOnly && addresses.some((address) => !address.endsWith("@memcoin.com"))) {
      throw Object.assign(new Error("External customer email is disabled until the internal test is approved"), {code: "EXTERNAL_EMAIL_DISABLED"});
    }
  }

  recipients(value) {
    return String(value || "").split(/[;,]/).map((address) => address.trim()).filter(Boolean).map((address) => ({emailAddress: {address}}));
  }

  async assertSendAllowed(companyId, mail, internalOnly) {
    const addresses = [mail.to, mail.cc, mail.bcc].filter(Boolean).flatMap((value) => String(value).split(/[;,]/)).map((value) => value.trim().toLowerCase()).filter(Boolean);
    const hasExternalRecipient = addresses.some((address) => !address.endsWith("@memcoin.com"));
    this.validateRecipients(mail, internalOnly === true || !this.allowExternal);
    if (hasExternalRecipient) {
      const connection = await this.connectionRef(companyId).get();
      if (!connection.exists || !connection.data().internalTestPassedAt) {
        throw Object.assign(new Error("Complete the internal email test before enabling customer email"), {code: "INTERNAL_TEST_REQUIRED"});
      }
    }
  }

  async sendMail(companyId, mail, {internalOnly, trackThread = false} = {}) {
    await this.assertSendAllowed(companyId, mail, internalOnly);
    const accessToken = await this.getAccessToken(companyId);
    const attachments = (mail.attachments || []).map((item) => ({"@odata.type": "#microsoft.graph.fileAttachment", name: item.filename, contentBytes: item.contentBase64}));
    const inline = attachmentBytes(mail.attachments || []) <= INLINE_ATTACHMENT_BYTES;
    const message = {
      subject: mail.subject,
      body: {contentType: "Text", content: mail.body},
      toRecipients: this.recipients(mail.to),
      ccRecipients: this.recipients(mail.cc),
      bccRecipients: this.recipients(mail.bcc),
      ...(inline ? {attachments} : {}),
    };
    if (!trackThread && inline) {
      await this.graphRequest("/me/sendMail", accessToken, {method: "POST", body: JSON.stringify({message, saveToSentItems: true})});
      return null;
    }
    const headers = trackThread ? {Prefer: 'IdType="ImmutableId"'} : {};
    const draft = await this.graphRequest("/me/messages", accessToken, {method: "POST", headers, body: JSON.stringify(message)});
    if (!draft?.id) throw new Error(trackThread ? "Outlook did not return an offer message reference" : "Outlook did not return a draft message reference");
    const draftPath = `/me/messages/${encodeURIComponent(draft.id)}`;
    if (!inline) {
      try {
        for (const attachment of attachments) {
          await this.graphRequest(`${draftPath}/attachments`, accessToken, {method: "POST", headers, body: JSON.stringify(attachment)});
        }
      } catch (error) {
        // Do not leave a half-built draft in the mailbox.
        await this.graphRequest(draftPath, accessToken, {method: "DELETE", headers}).catch(() => {});
        throw error;
      }
    }
    await this.graphRequest(`${draftPath}/send`, accessToken, {method: "POST", headers});
    return trackThread ? draft.id : null;
  }

  async replyToOffer(companyId, messageId, to, comment, beforeSend) {
    await this.assertSendAllowed(companyId, {to});
    const accessToken = await this.getAccessToken(companyId);
    const stopReason = await beforeSend();
    if (stopReason) return {stopReason};
    await this.graphRequest(`/me/messages/${encodeURIComponent(messageId)}/reply`, accessToken, {
      method: "POST",
      headers: {Prefer: 'IdType="ImmutableId"'},
      body: JSON.stringify({comment, message: {
        toRecipients: this.recipients(to),
        ccRecipients: [],
        bccRecipients: [],
      }}),
    });
    return {stopReason: null};
  }

  async status(companyId) {
    const issues = this.configurationIssues();
    if (issues.length) return {connected: false, requiresReconnect: false, mailbox: this.sender, configured: false, configurationIssues: issues};
    const snapshot = await this.connectionRef(companyId).get();
    if (!snapshot.exists) return {connected: false, requiresReconnect: false, mailbox: this.sender, configured: true};
    const data = snapshot.data();
    return {connected: data.status === "connected" && data.requiresReconnect !== true, requiresReconnect: data.requiresReconnect === true, mailbox: data.mailbox || this.sender, connectedAt: data.connectedAt || null, configured: true};
  }
}

module.exports = {MicrosoftGraphService, INLINE_ATTACHMENT_BYTES, encryptJson, decryptJson, base64Url, sha256};
