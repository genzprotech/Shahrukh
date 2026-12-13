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

test("threaded offers keep an immutable ID and reminders only reply with text", async () => {
  const requests = [];
  const service = new MicrosoftGraphService({db: new FakeDb(), config, fetchImpl: async (url, options) => {
    requests.push({url, ...options});
    return url.endsWith("/me/messages") ? response(201, {id: "offer/id"}) : response(202);
  }});
  service.getAccessToken = async () => "access";
  const to = "accounts@memcoin.com";
  const id = await service.sendMail("company-1", {
    to, subject: "Offer", body: "Attached", attachments: [{filename: "catalog.pdf", contentBase64: "cGRm"}],
  }, {trackThread: true});
  assert.equal(id, "offer/id");
  assert.equal(requests[0].headers.Prefer, 'IdType="ImmutableId"');
  assert.equal(JSON.parse(requests[0].body).attachments.length, 1);
  assert.match(requests[1].url, /offer%2Fid\/send$/);
  await service.replyToOffer("company-1", id, to, "Checking in", async () => null);
  assert.match(requests[2].url, /offer%2Fid\/reply$/);
  assert.deepEqual(JSON.parse(requests[2].body), {comment: "Checking in", message: {
    toRecipients: [{emailAddress: {address: to}}], ccRecipients: [], bccRecipients: [],
  }});
  await service.replyToOffer("company-1", id, to, "Skip", async () => "sales_order_recorded");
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
