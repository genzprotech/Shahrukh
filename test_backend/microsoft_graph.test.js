const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const {MicrosoftGraphService, encryptJson, decryptJson} = require("../backend/microsoft_graph");

class FakeSnapshot {
  constructor(value) { this.value = value; this.exists = value !== undefined; }
  data() { return this.value; }
}

class FakeRef {
  constructor(store, path) { this.store = store; this.path = path; }
  collection(name) { return new FakeCollection(this.store, `${this.path}/${name}`); }
  async get() { return new FakeSnapshot(this.store.get(this.path)); }
  async set(value, options) {
    const prior = this.store.get(this.path) || {};
    this.store.set(this.path, options?.merge ? {...prior, ...value} : value);
  }
  async update(value) {
    if (!this.store.has(this.path)) throw new Error("missing document");
    this.store.set(this.path, {...this.store.get(this.path), ...value});
  }
  async delete() { this.store.delete(this.path); }
}

class FakeCollection {
  constructor(store, path) { this.store = store; this.path = path; }
  doc(id) { return new FakeRef(this.store, `${this.path}/${id}`); }
}

class FakeDb {
  constructor() { this.store = new Map(); }
  collection(name) { return new FakeCollection(this.store, name); }
}

const key = crypto.randomBytes(32).toString("base64");
const config = {
  MICROSOFT_CLIENT_ID: "client",
  MICROSOFT_TENANT_ID: "tenant",
  MICROSOFT_REDIRECT_URI: "https://erp.memcoin.com/api/auth/microsoft/callback",
  MICROSOFT_SENDER: "memcosarfaraz@memcoin.com",
  MICROSOFT_CLIENT_SECRET: "secret",
  MICROSOFT_TOKEN_ENCRYPTION_KEY: key,
  MICROSOFT_EMAIL_ALLOW_EXTERNAL: "false",
};
const localConfig = {...config, APP_ENV: "local", LOCAL_EMAIL_TEST_ENABLED: "true", LOCAL_EMAIL_TEST_RECIPIENT: "test-mailbox@example.test"};
const memcoConfig = {...config, MEMCO_COMPANY_ID: "memco-demo", QUOTATION_REMINDERS_ENABLED: "false"};

function response(status, body) {
  return {
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
    text: async () => body === undefined ? "" : JSON.stringify(body),
  };
}

test("AES-GCM token encryption round-trips without storing plaintext", () => {
  const encrypted = encryptJson({access_token: "private-token"}, key);
  assert.equal(JSON.stringify(encrypted).includes("private-token"), false);
  assert.deepEqual(decryptJson(encrypted, key), {access_token: "private-token"});
});

test("missing local secrets are reported by name without exposing values", async () => {
  const service = new MicrosoftGraphService({db: new FakeDb(), config: {}});
  assert.deepEqual(service.configurationIssues(), [
    "MICROSOFT_CLIENT_SECRET",
    "MICROSOFT_TOKEN_ENCRYPTION_KEY",
  ]);
  await assert.rejects(
    service.createAuthorization({uid: "user-1", companyId: "company-1"}),
    /Microsoft email configuration is incomplete/,
  );
});

test("authorization URL uses delegated scopes, state, and PKCE", async () => {
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config});
  const result = await service.createAuthorization({uid: "user-1", companyId: "company-1"});
  const url = new URL(result.authorizationUrl);
  assert.equal(url.searchParams.get("code_challenge_method"), "S256");
  assert.ok(url.searchParams.get("code_challenge"));
  assert.ok(url.searchParams.get("state"));
  assert.match(url.searchParams.get("scope"), /Mail\.Send/);
  assert.match(url.searchParams.get("scope"), /offline_access/);
  assert.equal([...db.store.values()][0].verifier.value, undefined);
});

test("MEMCO requests Mail.ReadWrite for large attachments even with reminders disabled", async () => {
  const service = new MicrosoftGraphService({db: new FakeDb(), config: memcoConfig});
  assert.equal(service.reminderCompanyId, null);
  assert.match(service.scopes("memco-demo"), /Mail\.ReadWrite/);
  assert.doesNotMatch(service.scopes("other-company"), /Mail\.ReadWrite/);
  const result = await service.createAuthorization({uid: "user-1", companyId: "memco-demo"});
  assert.match(new URL(result.authorizationUrl).searchParams.get("scope"), /Mail\.ReadWrite/);
});

test("MEMCO OAuth exchange rejects a connection without Mail.ReadWrite", async () => {
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config: memcoConfig, fetchImpl: async (url) => url.includes("/token")
    ? response(200, {access_token: "access", refresh_token: "refresh", expires_in: 3600, scope: "User.Read Mail.Send offline_access"})
    : response(200, {mail: "memcosarfaraz@memcoin.com"})});
  const authorization = await service.createAuthorization({uid: "user-1", companyId: "memco-demo"});
  const state = new URL(authorization.authorizationUrl).searchParams.get("state");
  await assert.rejects(service.exchangeCallback({code: "code", state}), (error) => error.code === "MAIL_READWRITE_REQUIRED" && /Reconnect Outlook/.test(error.message));
});

test("an existing MEMCO connection without Mail.ReadWrite requires reconnect", async () => {
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config: memcoConfig});
  await service.connectionRef("memco-demo").set({status: "connected", requiresReconnect: false, mailbox: "memcosarfaraz@memcoin.com", tokens: encryptJson({access_token: "access", refresh_token: "refresh", scope: "User.Read Mail.Send offline_access"}, key), accessTokenExpiresAt: new Date(Date.now() + 3_600_000)});
  assert.equal((await service.status("memco-demo")).requiresReconnect, true);
  await assert.rejects(service.getAccessToken("memco-demo"), (error) => error.code === "MAIL_READWRITE_REQUIRED" && /Reconnect Outlook/.test(error.message));
});

test("callback rejects a Microsoft account other than the designated mailbox", async () => {
  const db = new FakeDb();
  const fetchImpl = async (url) => url.includes("/token")
    ? response(200, {access_token: "access", refresh_token: "refresh", expires_in: 3600, scope: "User.Read Mail.Send offline_access"})
    : response(200, {mail: "someone-else@memcoin.com"});
  const service = new MicrosoftGraphService({db, config, fetchImpl});
  const authorization = await service.createAuthorization({uid: "user-1", companyId: "company-1"});
  const state = new URL(authorization.authorizationUrl).searchParams.get("state");
  await assert.rejects(service.exchangeCallback({code: "code", state}), /Only memcosarfaraz@memcoin\.com/);
  assert.equal((await service.connectionRef("company-1").get()).exists, false);
});

test("expired access tokens refresh and rotate encrypted token storage", async () => {
  const db = new FakeDb();
  let tokenCalls = 0;
  const service = new MicrosoftGraphService({
    db,
    config,
    now: () => 10_000,
    fetchImpl: async () => {
      tokenCalls += 1;
      return response(200, {access_token: "fresh", refresh_token: "rotated", expires_in: 3600});
    },
  });
  await service.connectionRef("company-1").set({
    status: "connected",
    requiresReconnect: false,
    mailbox: "memcosarfaraz@memcoin.com",
    tokens: encryptJson({access_token: "expired", refresh_token: "refresh"}, key),
    accessTokenExpiresAt: new Date(9_000),
  });
  assert.equal(await service.getAccessToken("company-1"), "fresh");
  assert.equal(tokenCalls, 1);
  const saved = (await service.connectionRef("company-1").get()).data();
  assert.equal(decryptJson(saved.tokens, key).refresh_token, "rotated");
});

test("external recipients remain blocked before customer email enablement", async () => {
  const service = new MicrosoftGraphService({db: new FakeDb(), config});
  await assert.rejects(
    service.sendMail("company-1", {to: "customer@example.com", subject: "Quotation", body: "Attached", attachments: []}),
    /External customer email is disabled/,
  );
});

test("production allows an external To address and multiple Cc addresses when enabled", async () => {
  const externalConfig = {...config, MICROSOFT_EMAIL_ALLOW_EXTERNAL: "true"};
  let graphCall;
  const service = new MicrosoftGraphService({db: new FakeDb(), config: externalConfig, fetchImpl: async (url, options) => {
    graphCall = {url, options};
    return response(202);
  }});
  await service.connectionRef("company-1").set({status: "connected", requiresReconnect: false, internalTestPassedAt: new Date(), mailbox: "memcosarfaraz@memcoin.com", tokens: encryptJson({access_token: "access", refresh_token: "refresh"}, key), accessTokenExpiresAt: new Date(Date.now() + 3_600_000)});
  await service.sendMail("company-1", {to: "customer@example.com", cc: "sales@memcoin.com, manager@example.com", bcc: "", subject: "Quotation", body: "Attached", attachments: []});
  const message = JSON.parse(graphCall.options.body).message;
  assert.equal(service.sender, "memcosarfaraz@memcoin.com");
  assert.deepEqual(message.toRecipients.map((item) => item.emailAddress.address), ["customer@example.com"]);
  assert.deepEqual(message.ccRecipients.map((item) => item.emailAddress.address), ["sales@memcoin.com", "manager@example.com"]);
});

test("invalid To, Cc, or Bcc addresses are rejected", async () => {
  const service = new MicrosoftGraphService({db: new FakeDb(), config: {...config, MICROSOFT_EMAIL_ALLOW_EXTERNAL: "true"}});
  await assert.rejects(service.sendMail("company-1", {to: "not-an-email", cc: "", bcc: "", subject: "Quotation", body: "Attached", attachments: []}), /valid email address/);
  await assert.rejects(service.sendMail("company-1", {to: "customer@example.com", cc: "manager@example.com,broken", bcc: "", subject: "Quotation", body: "Attached", attachments: []}), /valid email address/);
});

test("sendMail posts PDF attachments only to the delegated /me endpoint", async () => {
  const db = new FakeDb();
  let graphCall;
  const service = new MicrosoftGraphService({
    db,
    config,
    fetchImpl: async (url, options) => {
      graphCall = {url, options};
      return response(202);
    },
  });
  await service.connectionRef("company-1").set({
    status: "connected",
    requiresReconnect: false,
    mailbox: "memcosarfaraz@memcoin.com",
    tokens: encryptJson({access_token: "access", refresh_token: "refresh"}, key),
    accessTokenExpiresAt: new Date(Date.now() + 3_600_000),
  });
  await service.sendMail("company-1", {
    to: "accounts@memcoin.com",
    cc: "",
    bcc: "",
    subject: "Quotation",
    body: "Attached",
    attachments: [{filename: "quotation.pdf", contentBase64: "cGRm"}],
  });
  assert.equal(graphCall.url, "https://graph.microsoft.com/v1.0/me/sendMail");
  const payload = JSON.parse(graphCall.options.body);
  assert.equal(payload.message.attachments[0].name, "quotation.pdf");
  assert.equal(payload.message.attachments[0].contentBytes, "cGRm");
});

test("local test mode requires the one exact recipient across To, Cc and Bcc", async () => {
  const service = new MicrosoftGraphService({db: new FakeDb(), config: localConfig});
  await assert.rejects(
    service.sendMail("company-1", {to: "other@example.test", cc: "", bcc: "", subject: "Quotation", body: "Attached", attachments: []}),
    /exactly match LOCAL_EMAIL_TEST_RECIPIENT/,
  );
  await assert.rejects(
    service.sendMail("company-1", {to: "test-mailbox@example.test", cc: "test-mailbox@example.test,other@example.test", bcc: "", subject: "Quotation", body: "Attached", attachments: []}),
    /exactly match LOCAL_EMAIL_TEST_RECIPIENT/,
  );
});

test("local delivery remains disabled unless explicitly enabled", async () => {
  const service = new MicrosoftGraphService({
    db: new FakeDb(),
    config: {...localConfig, LOCAL_EMAIL_TEST_ENABLED: "false"},
  });
  await assert.rejects(
    service.sendMail("company-1", {to: "test-mailbox@example.test", subject: "Quotation", body: "Attached", attachments: []}),
    (error) => error.code === "LOCAL_EMAIL_DISABLED" && /no message was sent/.test(error.message),
  );
});

test("local test mode sends exact recipients with attachment names and content", async () => {
  const db = new FakeDb();
  let graphCall;
  const service = new MicrosoftGraphService({db, config: localConfig, fetchImpl: async (url, options) => {
    graphCall = {url, options};
    return response(202);
  }});
  await service.connectionRef("company-1").set({status: "connected", requiresReconnect: false, mailbox: "memcosarfaraz@memcoin.com", tokens: encryptJson({access_token: "access", refresh_token: "refresh"}, key), accessTokenExpiresAt: new Date(Date.now() + 3_600_000)});
  await service.sendMail("company-1", {to: "test-mailbox@example.test", cc: "test-mailbox@example.test", bcc: "test-mailbox@example.test", subject: "Quotation", body: "Attached", attachments: [
    {filename: "quotation.pdf", contentBase64: "cGRm"},
    {filename: "catalogue.xlsx", contentBase64: "eHNseA=="},
  ]});
  const message = JSON.parse(graphCall.options.body).message;
  assert.equal(message.toRecipients[0].emailAddress.address, "test-mailbox@example.test");
  assert.deepEqual(message.attachments.map((item) => [item.name, item.contentBytes]), [["quotation.pdf", "cGRm"], ["catalogue.xlsx", "eHNseA=="]]);
});

test("local Graph rejection is surfaced and does not report success", async () => {
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config: localConfig, fetchImpl: async () => response(403, {error: {message: "Mailbox rejected"}})});
  await service.connectionRef("company-1").set({status: "connected", requiresReconnect: false, mailbox: "memcosarfaraz@memcoin.com", tokens: encryptJson({access_token: "access", refresh_token: "refresh"}, key), accessTokenExpiresAt: new Date(Date.now() + 3_600_000)});
  await assert.rejects(service.sendMail("company-1", {to: "test-mailbox@example.test", subject: "Quotation", body: "Attached", attachments: []}), /Mailbox rejected/);
});

function connectedService(fetchImpl, requests) {
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config, fetchImpl: async (url, options) => {
    requests.push({url, options});
    return fetchImpl(url, options);
  }});
  return {db, service};
}

test("large attachments use a Graph draft and upload session, preserving metadata", async () => {
  const requests = [];
  const {db, service} = connectedService(async (url) => {
    if (url.endsWith("/me/messages")) return response(201, {id: "draft-1"});
    if (url.endsWith("createUploadSession")) return response(200, {uploadUrl: "https://upload.example/session-1"});
    if (url === "https://upload.example/session-1") return response(201, {id: "attachment-1"});
    if (url.endsWith("/send")) return response(202);
    throw new Error(`unexpected URL ${url}`);
  }, requests);
  await service.connectionRef("company-1").set({status: "connected", requiresReconnect: false, mailbox: "memcosarfaraz@memcoin.com", tokens: encryptJson({access_token: "access", refresh_token: "refresh"}, key), accessTokenExpiresAt: new Date(Date.now() + 3_600_000)});
  const large = Buffer.alloc(4 * 1024 * 1024, 7).toString("base64");
  await service.sendMail("company-1", {to: "accounts@memcoin.com", subject: "Large", body: "Attached", attachments: [
    {filename: "quotation.pdf", contentType: "application/pdf", contentBase64: "cGRm"},
    {filename: "catalogue.xlsx", contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", contentBase64: large},
  ]});
  assert.equal(requests[0].url.endsWith("/me/messages"), true);
  const draft = JSON.parse(requests[0].options.body);
  assert.deepEqual(draft.attachments.map((item) => [item.name, item.contentType]), [["quotation.pdf", "application/pdf"]]);
  const session = JSON.parse(requests[1].options.body).AttachmentItem;
  assert.deepEqual([session.name, session.size, session.contentType], ["catalogue.xlsx", 4 * 1024 * 1024, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"]);
  assert.match(requests[2].options.headers["Content-Range"], /^bytes 0-\d+\/4194304$/);
  assert.equal(requests.at(-1).url.endsWith("/send"), true);
});

test("upload failure cleans up the draft and is surfaced", async () => {
  const requests = [];
  const {service} = connectedService(async (url) => {
    if (url.endsWith("/me/messages")) return response(201, {id: "draft-fail"});
    if (url.endsWith("createUploadSession")) return response(200, {uploadUrl: "https://upload.example/fail"});
    if (url === "https://upload.example/fail") return response(410, {error: {message: "expired"}});
    if (url.endsWith("/draft-fail")) return response(204);
    throw new Error(`unexpected URL ${url}`);
  }, requests);
  service.getAccessToken = async () => "access";
  const large = Buffer.alloc(4 * 1024 * 1024, 8).toString("base64");
  await assert.rejects(service.sendMail("company-1", {to: "accounts@memcoin.com", subject: "Large", body: "Attached", attachments: [{filename: "catalogue.pdf", contentBase64: large}]}), (error) => error.code === "UPLOAD_SESSION_EXPIRED");
  assert.equal(requests.some(({url, options}) => options.method === "DELETE" && url.endsWith("/draft-fail")), true);
});

test("threaded offers keep an immutable ID and reminders only reply with text", async () => {
  const requests = [];
  const db = new FakeDb();
  const service = new MicrosoftGraphService({db, config: {...config, MICROSOFT_EMAIL_ALLOW_EXTERNAL: "true"}, fetchImpl: async (url, options) => {
    requests.push({url, ...options});
    return url.endsWith("/me/messages") ? response(201, {id: "offer/id"}) : response(202);
  }});
  service.getAccessToken = async () => "access";
  await service.connectionRef("company-1").set({internalTestPassedAt: new Date()});
  const to = "accounts@memcoin.com";
  const id = await service.sendMail("company-1", {
    to, subject: "Offer", body: "Attached", attachments: [{filename: "catalog.pdf", contentBase64: "cGRm"}],
  }, {trackThread: true});
  assert.equal(id, "offer/id");
  assert.equal(requests[0].headers.Prefer, 'IdType="ImmutableId"');
  assert.equal(JSON.parse(requests[0].body).attachments.length, 1);
  assert.match(requests[1].url, /offer%2Fid\/send$/);
  await service.replyToOffer("company-1", id, to, "cc@example.com", "Checking in", async () => null);
  assert.match(requests[2].url, /offer%2Fid\/reply$/);
  assert.deepEqual(JSON.parse(requests[2].body), {comment: "Checking in", message: {
    toRecipients: [{emailAddress: {address: to}}], ccRecipients: [{emailAddress: {address: "cc@example.com"}}], bccRecipients: [],
  }});
  await service.replyToOffer("company-1", id, to, "", "Skip", async () => "sales_order_recorded");
  assert.equal(requests.length, 3);
});

test("attachments too large for one Graph request are added to a draft one by one", async () => {
  const requests = [];
  const service = new MicrosoftGraphService({db: new FakeDb(), config, fetchImpl: async (url, options) => {
    requests.push({url, ...options});
    if (url.endsWith("/me/messages")) return response(201, {id: "draft-1"});
    if (url.endsWith("/attachments")) return response(201, {id: "att"});
    return response(202);
  }});
  service.getAccessToken = async () => "access";
  const file = (name) => ({filename: name, contentBase64: Buffer.alloc(2 * 1024 * 1024).toString("base64")});
  const id = await service.sendMail("company-1", {
    to: "accounts@memcoin.com", subject: "Quotation", body: "Attached",
    attachments: [file("quotation.pdf"), file("catalog.pdf")],
  });
  assert.equal(id, null);
  assert.deepEqual(requests.map((item) => `${item.method} ${item.url.replace("https://graph.microsoft.com/v1.0", "")}`), [
    "POST /me/messages",
    "POST /me/messages/draft-1/attachments",
    "POST /me/messages/draft-1/attachments",
    "POST /me/messages/draft-1/send",
  ]);
  assert.equal(JSON.parse(requests[0].body).attachments, undefined);
  assert.equal(JSON.parse(requests[2].body).name, "catalog.pdf");
});

test("a failed attachment upload deletes the draft instead of sending it", async () => {
  const requests = [];
  const service = new MicrosoftGraphService({db: new FakeDb(), config, fetchImpl: async (url, options) => {
    requests.push({url, ...options});
    if (url.endsWith("/me/messages")) return response(201, {id: "draft-1"});
    if (url.endsWith("/attachments")) return response(413, {error: {message: "Request too large"}});
    return response(204);
  }});
  service.getAccessToken = async () => "access";
  const big = {filename: "big.pdf", contentBase64: Buffer.alloc(3 * 1024 * 1024 - 1).toString("base64")};
  await assert.rejects(
    service.sendMail("company-1", {to: "accounts@memcoin.com", subject: "Quotation", body: "Attached", attachments: [big]}),
    /Request too large/,
  );
  assert.equal(requests.at(-1).method, "DELETE");
  assert.ok(!requests.some((item) => item.url.endsWith("/send")));
});

test("a large file plus small files over the inline budget keeps every Graph request under 4 MB", async () => {
  const requests = [];
  const service = new MicrosoftGraphService({db: new FakeDb(), config, fetchImpl: async (url, options) => {
    requests.push({url, ...options});
    if (url.endsWith("/me/messages")) return response(201, {id: "draft-1"});
    if (url.endsWith("createUploadSession")) return response(200, {uploadUrl: "https://upload.example/session-1"});
    if (url.endsWith("/attachments")) return response(201, {id: "att"});
    if (url === "https://upload.example/session-1") return response(201, {id: "att-large"});
    return response(202);
  }});
  service.getAccessToken = async () => "access";
  const file = (name, size) => ({filename: name, contentBase64: Buffer.alloc(size).toString("base64")});
  await service.sendMail("company-1", {
    to: "accounts@memcoin.com", subject: "Quotation", body: "Attached",
    attachments: [file("quotation.pdf", 2 * 1024 * 1024), file("catalog.pdf", 2 * 1024 * 1024), file("big.pdf", 5 * 1024 * 1024)],
  });
  assert.deepEqual(requests.map((item) => `${item.method} ${item.url.replace("https://graph.microsoft.com/v1.0", "")}`), [
    "POST /me/messages",
    "POST /me/messages/draft-1/attachments",
    "POST /me/messages/draft-1/attachments",
    "POST /me/messages/draft-1/attachments/createUploadSession",
    "PUT https://upload.example/session-1",
    "PUT https://upload.example/session-1",
    "POST /me/messages/draft-1/send",
  ]);
  assert.equal(JSON.parse(requests[0].body).attachments, undefined);
  for (const item of requests) assert.ok((item.body?.length || 0) < 4 * 1024 * 1024);
});
