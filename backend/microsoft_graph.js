const crypto = require("crypto");

const GRAPH_ROOT = "https://graph.microsoft.com/v1.0";
const AUTHORIZED_SENDER = "memcosarfaraz@memcoin.com";
// Graph rejects REST requests over 4 MB. Files under 3 MB can be sent inline or
// posted to a draft one at a time; larger files need an attachment upload session.
const DIRECT_ATTACHMENT_LIMIT = 3 * 1024 * 1024;
const INLINE_ATTACHMENT_BYTES = Math.floor(2.5 * 1024 * 1024);
// Upload session chunks must be a multiple of 320 KiB and under 4 MB.
const UPLOAD_CHUNK_SIZE = 320 * 1024 * 10;

function decodedBytes(item) {
  return Buffer.byteLength(item.contentBase64 || "", "base64");
}

function fileAttachment(item) {
  return {"@odata.type": "#microsoft.graph.fileAttachment", name: item.filename, contentType: item.contentType || "application/octet-stream", contentBytes: item.contentBase64};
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
    this.config = config;
    this.fetch = fetchImpl;
    this.now = now;
    this.clientId = config.MICROSOFT_CLIENT_ID || "25210be3-7c29-4a84-843d-06453b4949e4";
    this.tenantId = config.MICROSOFT_TENANT_ID || "01aaa803-0b30-46bb-9442-ec0a27d7f03e";
    this.redirectUri = config.MICROSOFT_REDIRECT_URI || "https://erp.memcoin.com/api/auth/microsoft/callback";
    this.sender = AUTHORIZED_SENDER;
    this.clientSecret = config.MICROSOFT_CLIENT_SECRET;
    this.encryptionKey = config.MICROSOFT_TOKEN_ENCRYPTION_KEY;
    this.allowExternal = config.MICROSOFT_EMAIL_ALLOW_EXTERNAL === "true";
    this.localEmailTestEnabled = config.APP_ENV === "local" && config.LOCAL_EMAIL_TEST_ENABLED === "true";
    this.localEmailTestRecipient = String(config.LOCAL_EMAIL_TEST_RECIPIENT || "").trim().toLowerCase();
    this.internalTestRecipient = (config.APP_ENV === "local" && this.localEmailTestRecipient
      ? this.localEmailTestRecipient
      : (config.MICROSOFT_INTERNAL_TEST_RECIPIENT || this.sender)).toLowerCase();
    this.memcoCompanyId = String(config.MEMCO_COMPANY_ID || "").trim();
    this.largeAttachmentSupportEnabled = config.MICROSOFT_LARGE_ATTACHMENTS_ENABLED !== "false";
    this.reminderCompanyId = config.QUOTATION_REMINDERS_ENABLED === "true" ? config.MEMCO_COMPANY_ID : null;
  }

  get authority() {
    return `https://login.microsoftonline.com/${encodeURIComponent(this.tenantId)}/oauth2/v2.0`;
  }

  scopes(companyId) {
    const needsReadWrite = this.largeAttachmentSupportEnabled && companyId === this.memcoCompanyId;
    const needsReminderScopes = companyId === this.reminderCompanyId;
    return "openid profile User.Read Mail.Send offline_access" +
      (needsReadWrite || needsReminderScopes ? " Mail.ReadWrite" : "");
  }

  requiresReadWrite(companyId) {
    return this.largeAttachmentSupportEnabled && companyId === this.memcoCompanyId;
  }

  hasScope(tokens, scope) {
    return String(tokens?.scope || "").toLowerCase().split(/\s+/).includes(scope.toLowerCase());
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
    if (this.requiresReadWrite(pending.companyId) && !grantedScopes.includes("mail.readwrite")) {
      throw Object.assign(new Error("Large attachment support requires delegated Microsoft Graph Mail.ReadWrite. Reconnect Outlook and grant this permission."), {code: "MAIL_READWRITE_REQUIRED"});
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
      grantedScopes: grantedScopes.filter(Boolean),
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
    if (this.requiresReadWrite(companyId) && !this.hasScope(tokens, "mail.readwrite")) {
      throw Object.assign(new Error("Large attachment support requires delegated Microsoft Graph Mail.ReadWrite. Reconnect Outlook and grant this permission."), {code: "MAIL_READWRITE_REQUIRED", status: 409});
    }
    const expiresAt = new Date(connection.accessTokenExpiresAt.toDate ? connection.accessTokenExpiresAt.toDate() : connection.accessTokenExpiresAt).getTime();
    if (expiresAt > this.now() + 120000) return tokens.access_token;
    try {
      const refreshed = await this.tokenRequest({
        grant_type: "refresh_token",
        client_id: this.clientId,
        client_secret: required(this.clientSecret, "MICROSOFT_CLIENT_SECRET"),
        redirect_uri: this.redirectUri,
        refresh_token: required(tokens.refresh_token, "Microsoft refresh token"),
        scope: this.scopes(companyId),
      });
      const merged = {...tokens, ...refreshed, refresh_token: refreshed.refresh_token || tokens.refresh_token};
      if (this.requiresReadWrite(companyId) && !this.hasScope(merged, "mail.readwrite")) {
        throw Object.assign(new Error("Microsoft token refresh did not preserve delegated Mail.ReadWrite. Reconnect Outlook."), {code: "MAIL_READWRITE_REQUIRED", status: 409});
      }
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

  async uploadLargeAttachment(draftId, attachment, accessToken, headers = {}) {
    const bytes = Buffer.from(attachment.contentBase64, "base64");
    const session = await this.graphRequest(`/me/messages/${encodeURIComponent(draftId)}/attachments/createUploadSession`, accessToken, {
      method: "POST",
      headers,
      body: JSON.stringify({AttachmentItem: {
        attachmentType: "file",
        name: attachment.filename,
        size: bytes.length,
        contentType: attachment.contentType || "application/octet-stream",
      }}),
    });
    if (!session?.uploadUrl) throw new Error("Microsoft Graph did not return an attachment upload URL");
    for (let offset = 0; offset < bytes.length; offset += UPLOAD_CHUNK_SIZE) {
      const end = Math.min(offset + UPLOAD_CHUNK_SIZE, bytes.length) - 1;
      const response = await this.fetch(session.uploadUrl, {
        method: "PUT",
        headers: {
          "Content-Length": String(end - offset + 1),
          "Content-Range": `bytes ${offset}-${end}/${bytes.length}`,
          "Content-Type": "application/octet-stream",
        },
        body: bytes.subarray(offset, end + 1),
      });
      if (!response.ok) {
        const detail = response.status === 404 || response.status === 410 ? "Microsoft Graph attachment upload session expired" : `Microsoft Graph attachment upload failed (${response.status})`;
        throw Object.assign(new Error(detail), {code: response.status === 404 || response.status === 410 ? "UPLOAD_SESSION_EXPIRED" : "UPLOAD_FAILED", graphStatus: response.status});
      }
    }
  }

  validateRecipients(mail, internalOnly = !this.allowExternal) {
    const addresses = [mail.to, mail.cc, mail.bcc].filter(Boolean).flatMap((value) => String(value).split(/[;,]/)).map((value) => value.trim().toLowerCase()).filter(Boolean);
    if (!addresses.length) throw Object.assign(new Error("At least one recipient is required"), {status: 400});
    const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
    if (addresses.some((address) => !emailPattern.test(address))) {
      throw Object.assign(new Error("Every recipient must be a valid email address"), {status: 400});
    }
    if (internalOnly && addresses.some((address) => !address.endsWith("@memcoin.com"))) {
      throw Object.assign(new Error("External customer email is disabled until the internal test is approved"), {code: "EXTERNAL_EMAIL_DISABLED"});
    }
  }

  recipients(value) {
    return String(value || "").split(/[;,]/).map((address) => address.trim()).filter(Boolean).map((address) => ({emailAddress: {address}}));
  }

  async assertSendAllowed(companyId, mail, internalOnly) {
    const addresses = [mail.to, mail.cc, mail.bcc].filter(Boolean).flatMap((value) => String(value).split(/[;,]/)).map((value) => value.trim().toLowerCase()).filter(Boolean);
    if (this.config?.APP_ENV === "local") {
      this.validateRecipients(mail, false);
      if (!this.localEmailTestEnabled) {
        throw Object.assign(new Error("Local email testing is disabled; no message was sent"), {code: "LOCAL_EMAIL_DISABLED", status: 403});
      }
      if (!this.localEmailTestRecipient || addresses.length === 0 || addresses.some((address) => address !== this.localEmailTestRecipient)) {
        throw Object.assign(new Error("Every To, Cc and Bcc address must exactly match LOCAL_EMAIL_TEST_RECIPIENT"), {code: "LOCAL_EMAIL_RECIPIENT_NOT_ALLOWED", status: 403});
      }
      return;
    }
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
    const attachments = mail.attachments || [];
    const smallAttachments = attachments.filter((item) => decodedBytes(item) < DIRECT_ATTACHMENT_LIMIT);
    const largeAttachments = attachments.filter((item) => decodedBytes(item) >= DIRECT_ATTACHMENT_LIMIT);
    // Small files ride along in the first request when they fit; otherwise each is
    // posted to the draft separately so no single Graph request exceeds 4 MB.
    const inline = smallAttachments.reduce((sum, item) => sum + decodedBytes(item), 0) <= INLINE_ATTACHMENT_BYTES;
    const message = {
      subject: mail.subject,
      body: {contentType: "Text", content: mail.body},
      toRecipients: this.recipients(mail.to),
      ccRecipients: this.recipients(mail.cc),
      bccRecipients: this.recipients(mail.bcc),
      ...(inline ? {attachments: smallAttachments.map(fileAttachment)} : {}),
    };
    if (inline && !largeAttachments.length && !trackThread) {
      await this.graphRequest("/me/sendMail", accessToken, {method: "POST", body: JSON.stringify({message, saveToSentItems: true})});
      return null;
    }
    const headers = {Prefer: 'IdType="ImmutableId"'};
    let draftId;
    try {
      const draft = await this.graphRequest("/me/messages", accessToken, {method: "POST", headers, body: JSON.stringify(message)});
      draftId = draft?.id;
      if (!draftId) throw new Error(trackThread ? "Outlook did not return an offer message reference" : "Outlook did not return a draft message reference");
      const draftPath = `/me/messages/${encodeURIComponent(draftId)}`;
      if (!inline) {
        for (const attachment of smallAttachments) {
          await this.graphRequest(`${draftPath}/attachments`, accessToken, {method: "POST", headers, body: JSON.stringify(fileAttachment(attachment))});
        }
      }
      for (const attachment of largeAttachments) await this.uploadLargeAttachment(draftId, attachment, accessToken, headers);
      await this.graphRequest(`${draftPath}/send`, accessToken, {method: "POST", headers});
      return trackThread ? draftId : null;
    } catch (error) {
      // Do not leave a half-built draft in the mailbox.
      if (draftId) {
        await this.graphRequest(`/me/messages/${encodeURIComponent(draftId)}`, accessToken, {method: "DELETE", headers}).catch(() => {});
      }
      throw error;
    }
  }

  async replyToOffer(companyId, messageId, to, cc, comment, beforeSend) {
    await this.assertSendAllowed(companyId, {to, cc});
    const accessToken = await this.getAccessToken(companyId);
    const stopReason = await beforeSend();
    if (stopReason) return {stopReason};
    await this.graphRequest(`/me/messages/${encodeURIComponent(messageId)}/reply`, accessToken, {
      method: "POST",
      headers: {Prefer: 'IdType="ImmutableId"'},
      body: JSON.stringify({comment, message: {
        toRecipients: this.recipients(to),
        ccRecipients: this.recipients(cc),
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
    let missingReadWrite = false;
    if (this.requiresReadWrite(companyId)) {
      try {
        const tokens = decryptJson(data.tokens, this.encryptionKey);
        missingReadWrite = !this.hasScope(tokens, "mail.readwrite");
      } catch (_) {
        missingReadWrite = true;
      }
    }
    return {connected: data.status === "connected" && data.requiresReconnect !== true && !missingReadWrite, requiresReconnect: data.requiresReconnect === true || missingReadWrite, mailbox: data.mailbox || this.sender, connectedAt: data.connectedAt || null, configured: true};
  }
}

module.exports = {MicrosoftGraphService, DIRECT_ATTACHMENT_LIMIT, INLINE_ATTACHMENT_BYTES, encryptJson, decryptJson, base64Url, sha256};
