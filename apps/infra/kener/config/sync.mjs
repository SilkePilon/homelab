// Applies monitors.json, site.json and custom.css to Kener. Safe to repeat.
// Run by ../sync-job.yaml. Only Node built-ins, no dependencies.
import { readFileSync } from "node:fs";

const { KENER_URL, ORIGIN, ADMIN_EMAIL, ADMIN_PASSWORD } = process.env;
for (const [name, value] of Object.entries({ KENER_URL, ORIGIN, ADMIN_EMAIL, ADMIN_PASSWORD })) {
  if (!value) throw new Error(`${name} is not set`);
}

const read = (file) => readFileSync(new URL(file, import.meta.url), "utf8");
const { monitors, remove } = JSON.parse(read("monitors.json"));
const { site, page } = JSON.parse(read("site.json"));
const KEY_NAME = "git-sync";

const request = (path, init = {}) =>
  fetch(KENER_URL + path, { redirect: "manual", signal: AbortSignal.timeout(30_000), ...init });

// Posts a sign-in page form. Returns the session cookie, or null when refused.
async function account(action, fields) {
  const res = await request(`/account/signin?/${action}`, {
    method: "POST",
    headers: { origin: ORIGIN, accept: "application/json", "x-sveltekit-action": "true" },
    body: new URLSearchParams(fields),
  });
  const cookie = res.headers.getSetCookie().find((c) => c.startsWith("kener-user="));
  if (cookie) return cookie.split(";")[0];
  // The full answer repeats the email address, so log only Kener's reason.
  const reason = (await res.text()).match(/Set up[^"\\]+|Invalid[^"\\]+|User does not exist/)?.[0];
  console.log(`${action} not possible: ${reason ?? `HTTP ${res.status}`}`);
  return null;
}

const credentials = { email: ADMIN_EMAIL, password: ADMIN_PASSWORD };
// Kener refuses a login while it has no users, and a signup once it has one.
const cookie = (await account("login", credentials)) ?? (await account("signup", { name: "Admin", ...credentials }));
if (!cookie) throw new Error("Cannot sign in. Does ADMIN_PASSWORD in Infisical match the account in Kener?");

async function manage(action, data = {}) {
  const res = await request("/manage/api", {
    method: "POST",
    headers: { cookie, origin: ORIGIN, "content-type": "application/json" },
    body: JSON.stringify({ action, data }),
  });
  if (!res.ok) throw new Error(`${action}: HTTP ${res.status} ${await res.text()}`);
  return res.json();
}

// API keys have full access and never expire, so this one only lives as long
// as the job. Also clears a key left behind by a run that was killed.
async function deleteKeys() {
  for (const key of await manage("getAPIKeys")) {
    if (key.name === KEY_NAME) await manage("deleteApiKey", { id: key.id });
  }
}

await deleteKeys();
const { apiKey } = await manage("createNewApiKey", { name: KEY_NAME });

async function api(method, path, body, allowed = []) {
  const res = await request(`/api/v4${path}`, {
    method,
    headers: { authorization: `Bearer ${apiKey}`, "content-type": "application/json" },
    body: body && JSON.stringify(body),
  });
  if (!res.ok && !allowed.includes(res.status)) {
    throw new Error(`${method} ${path}: HTTP ${res.status} ${await res.text()}`);
  }
  return res;
}

async function applyMonitor({ tag, url, icon, members, ...fields }) {
  const monitor = {
    cron: "* * * * *",
    // Served from ../icons, see the volume in deployment.yaml.
    image: icon ? `/icons/${icon}` : null,
    ...fields,
    ...(members
      ? {
          monitor_type: "GROUP",
          type_data: {
            monitors: members.map((m) => ({ tag: m.tag, weight: 1 / members.length })),
            // Members can take up to 10 s, and the group needs this minute's result.
            executionDelay: 12000,
            latencyCalculation: "AVG",
            memberDisplay: "INLINE",
          },
        }
      : {
          monitor_type: "API",
          // Two failed checks in a row before it counts as down.
          confirmation_threshold: 2,
          type_data: { url, method: "GET", timeout: 10000 },
        }),
  };
  const exists = (await api("GET", `/monitors/${tag}`, undefined, [404])).ok;
  if (exists) await api("PATCH", `/monitors/${tag}`, monitor);
  else await api("POST", "/monitors", { tag, ...monitor });
  console.log(`monitor ${tag}: ${exists ? "updated" : "created"}`);
}

try {
  for (const monitor of monitors) {
    // Kener only accepts a group whose members already exist.
    for (const member of monitor.members ?? []) await applyMonitor(member);
    await applyMonitor(monitor);
  }

  // Before the removals, so the page never points at a deleted monitor.
  await api("PATCH", "/pages/~home", { ...page, monitors: monitors.map((m) => m.tag) });

  for (const tag of remove) {
    if ((await api("DELETE", `/monitors/${tag}`, undefined, [404])).ok) console.log(`monitor ${tag}: removed`);
  }

  for (const [key, value] of Object.entries({ ...site, customCSS: read("custom.css") })) {
    await api("PATCH", `/site/${key}`, { value });
  }
  console.log("page and site settings applied");
} finally {
  await deleteKeys();
}
