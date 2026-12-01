import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, onTestFinished, vi } from "vitest";
import { Providers } from "../src/Providers";
import { clearConnection, setConnection } from "../src/api";

afterEach(() => { clearConnection(); vi.unstubAllGlobals(); vi.restoreAllMocks(); });
it("reconnects a revoked sandboxed-owned Anthropic account using its existing identity", async () => {
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  let connected = false;
  const fetch = vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/oauth/callback")) {
      expect(url).toContain("/expired-account/");
      expect(JSON.parse(options!.body as string)).toEqual({ method_index: 0, code: "authorized-code" });
      connected = true;
      return new Response(JSON.stringify({ status: { type: "connected" } }));
    }
    const data = url.endsWith("/cloud/accounts") ? [] : url.endsWith("/providers") ? [{ id: "expired-account", provider_type: "anthropic", name: "Claude account", uses_oauth: true, credential_owner: "sandboxed_sh", account_email: "account@example.test", status: { type: connected ? "connected" : "needs_reauth", reason: connected ? undefined : "Refresh token revoked" } }]
      : url.endsWith("/oauth/authorize") ? { url: "https://example.test/authorize", method: "code", instructions: "Paste the authorization code." }
      : {};
    return new Response(JSON.stringify(data));
  });
  vi.stubGlobal("fetch", fetch);
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Claude account", exact: true }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Reconnect", exact: true }));
  const input = await screen.findByLabelText("Authorization code or redirect URL");
  expect(screen.getByText(/Sign in as account@example.test/)).toBeTruthy();
  fireEvent.input(input, { target: { value: "authorized-code" } });
  fireEvent.click(screen.getByRole("button", { name: "Submit callback" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  await screen.findByText("Connected");
  expect(fetch.mock.calls.some(([url, options]) => url.includes("cli-proxy-login") && options?.method === "POST")).toBe(false);
});
it("exposes API key editing and keeps real error details", async () => {
  setConnection("http://core.test", "test-token");
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/cloud/accounts") ? [] : url.endsWith("/zai/usage") ? {provider_type:"zai",error:"Account unavailable"} : url.endsWith("/minimax/usage") ? {provider_type:"minimax",model_usage:[]} : url.endsWith("/providers")
    ? ["muse", "custom", "minimax", "zai"].map(id => ({ id, name: id, provider_type: id, uses_oauth: false, status: { type: "connected" } }))
    : url.endsWith("/zai/usage") ? {provider_type:"zai",error:"Account unavailable"} : url.endsWith("/minimax/usage") ? {provider_type:"minimax",model_usage:[]} : { entries: { muse: { provider_type: "muse" }, custom: { provider_type: "custom" }, minimax: { provider_type: "minimax", model_usage: [] }, zai: { provider_type: "zai", error: "Account unavailable" } } }))));
  render(() => <Providers />);
  await screen.findAllByText("muse");
  await waitFor(() => expect(screen.getByRole("button", { name: /^zai/ })).toBeTruthy());
  for (const name of ["muse", "custom", "minimax"]) expect(screen.getByRole("button", { name: `Actions for ${name}`, exact: true })).toBeTruthy();
  expect(screen.getByRole("heading", { name: "API keys" }).closest("section")!.querySelectorAll(".p-acc-chev")).toHaveLength(4);
  fireEvent.click(screen.getByRole("button", { name: /^zai/ }));
  expect(await screen.findByText("Account unavailable")).toBeTruthy();
});

it("removes an API key provider from its actions menu", async () => {
  setConnection("http://core.test", "test-token");
  let deleted = false;
  const fetch = vi.fn(async (url: string, options?: RequestInit) => {
    if (options?.method === "DELETE") { expect(url).toContain("/api/ai/providers/stale-muse"); deleted = true; return new Response("{}"); }
    const data = url.endsWith("/cloud/accounts") ? [] : url.endsWith("/providers")
      ? (deleted ? [] : [{ id: "stale-muse", name: "Meta Muse API", provider_type: "muse", uses_oauth: false, enabled: false, status: { type: "connected" } }])
      : {};
    return new Response(JSON.stringify(data));
  });
  vi.stubGlobal("fetch", fetch);
  // Harness pickers reload their model lists on this event.
  const changed = vi.fn();
  window.addEventListener("orb:providers-refresh", changed);
  onTestFinished(() => window.removeEventListener("orb:providers-refresh", changed));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Meta Muse API", exact: true }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Remove provider…", exact: true }));
  expect(await screen.findByText("This deletes the provider and its saved API key. Running work may need another account.")).toBeTruthy();
  fireEvent.click(screen.getByRole("button", { name: "Remove provider and credentials" }));
  await waitFor(() => expect(deleted).toBe(true));
  await waitFor(() => expect(screen.queryByText("Meta Muse API")).toBeNull());
  expect(changed).toHaveBeenCalledTimes(1);
});

it.each(["3be8246a-6fa4-41a5-948c-f0d333e6e247", "subscription-work"])("preserves reconnect account %s throughout the CLIProxy callback", async (id) => {
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  const fetch = vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/cli-proxy-login")) {
      if (options?.method !== "POST") return new Response(JSON.stringify({available:true,providers:[]}));
      expect(JSON.parse(options!.body as string)).toEqual({ provider: "anthropic", provider_id: id });
      return new Response(JSON.stringify({ session_id: "proxy-session", auth_url: "https://claude.ai/oauth/authorize", flow: "code", instructions: "Paste the Claude authorization code." }));
    }
    if (url.endsWith("/callback")) {
      expect(JSON.parse(options!.body as string)).toEqual({ url: "approved-code#state" });
      return new Response(JSON.stringify({ status: "completed" }));
    }
    return new Response(JSON.stringify(url.endsWith("/cloud/accounts") ? [] : url.endsWith("/providers") ? [{ id, provider_type: "anthropic", name: "Proxy Claude", enabled: true, uses_oauth: true, credential_owner: "cli_proxy", status: { type: "needs_reauth" } }] : {}));
  });
  vi.stubGlobal("fetch", fetch);
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Proxy Claude", exact: true }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Reconnect", exact: true }));
  const input = await screen.findByLabelText("Authorization code or redirect URL");
  expect(screen.getByText("Paste the Claude authorization code.")).toBeTruthy();
  fireEvent.input(input, { target: { value: "approved-code#state" } });
  fireEvent.click(screen.getByRole("button", { name: "Submit callback" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(fetch.mock.calls.some(([url]) => url.includes("/oauth/"))).toBe(false);
});

it("adds a second subscription through the backend capability list without a reconnect target", async () => {
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  const requests: RequestInit[] = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/cli-proxy-login")) {
      if (options?.method === "POST") {
        requests.push(options);
        return new Response(JSON.stringify({session_id:"new-session",auth_url:"https://example.test/login",flow:"code",instructions:"Approve the new account."}));
      }
      return new Response(JSON.stringify({available:true,providers:[{id:"anthropic",name:"Claude Pro/Max"}]}));
    }
    if (url.endsWith("/callback")) return new Response(JSON.stringify({status:"completed"}));
    return new Response(JSON.stringify(url.endsWith("/providers") || url.endsWith("/cloud/accounts") ? [] : {}));
  }));
  render(() => <Providers />);
  const add = await screen.findByRole("button", {name:"Add subscription account"});
  await waitFor(() => expect((add as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(add);
  expect(screen.getByRole("radio", {name:/Mistral Vibe/i})).toBeTruthy();
  fireEvent.click(screen.getByRole("button", {name:"Continue in browser"}));
  const input = await screen.findByLabelText("Authorization code or redirect URL");
  expect(JSON.parse(requests[0].body as string)).toEqual({provider:"anthropic"});
  fireEvent.input(input,{target:{value:"approved-code"}});
  fireEvent.click(screen.getByRole("button",{name:"Submit callback"}));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
});

it("warns that removing a combined provider also deletes its independent API key", async () => {
  setConnection("http://core.test", "test-token");
  let deleted = false;
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    if (options?.method === "DELETE") { deleted = true; return new Response(JSON.stringify({status:"ok"})); }
    const data = url.endsWith("/providers") ? [{id:"combined",name:"Combined account",provider_type:"anthropic",uses_oauth:true,has_api_key:true,credential_owner:"cli_proxy",status:{type:"connected"}}] : url.endsWith("/cloud/accounts") ? [] : {};
    return new Response(JSON.stringify(data));
  }));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", {name:"Actions for Combined account",exact:true}));
  fireEvent.click(screen.getByRole("menuitem", {name:"Remove provider…",exact:true}));
  expect(screen.getByText(/any independent API key saved on this provider/)).toBeTruthy();
  expect(deleted).toBe(false);
  fireEvent.click(screen.getByRole("button", {name:"Remove provider and credentials",exact:true}));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(deleted).toBe(true);
});

it("connects Mistral Vibe through its own browser flow and polls without a callback", async () => {
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  const fetch = vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/cli-proxy-login")) return new Response(JSON.stringify({available:true,providers:[{id:"mistral",name:"Mistral Vibe"}]}));
    if (url.endsWith("/mistral-login")) {
      expect(JSON.parse(options!.body as string)).toEqual({provider:"mistral"});
      return new Response(JSON.stringify({session_id:"mistral-test",auth_url:"https://console.mistral.ai/vibe/sign-in/test",flow:"device",instructions:"Approve Mistral Vibe."}));
    }
    if (url.endsWith("/mistral-login/mistral-test")) return new Response(JSON.stringify({status:"completed"}));
    return new Response(JSON.stringify(url.endsWith("/providers") || url.endsWith("/cloud/accounts") ? [] : {}));
  });
  vi.stubGlobal("fetch", fetch);
  render(() => <Providers />);
  const add = await screen.findByRole("button", {name:"Add subscription account"});
  await waitFor(() => expect((add as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(add);
  fireEvent.click(screen.getByRole("button", {name:"Continue in browser"}));
  expect(await screen.findByText("Approve Mistral Vibe.")).toBeTruthy();
  expect(screen.queryByLabelText("Authorization code or redirect URL")).toBeNull();
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull(), {timeout:4000});
  expect(fetch.mock.calls.some(([url]) => url.endsWith("/callback"))).toBe(false);
});

it("reconnects a backend-owned Mistral subscription without changing its account ID", async () => {
  const id = "3be8246a-6fa4-41a5-948c-f0d333e6e247";
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  let started = false;
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/mistral-login")) {
      expect(JSON.parse(options!.body as string)).toEqual({provider:"mistral",provider_id:id});
      started = true;
      return new Response(JSON.stringify({session_id:"mistral-reconnect",auth_url:"https://console.mistral.ai/vibe/sign-in/test",flow:"device"}));
    }
    const data = url.endsWith("/providers") ? [{id,name:"Mistral Vibe",provider_type:"mistral",uses_oauth:true,credential_owner:"sandboxed_sh",enabled:true,status:{type:"connected"}}] : url.endsWith("/cli-proxy-login") ? {available:true,providers:[]} : url.endsWith("/cloud/accounts") ? [] : {};
    return new Response(JSON.stringify(data));
  }));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", {name:"Actions for Mistral Vibe",exact:true}));
  fireEvent.click(screen.getByRole("menuitem", {name:"Re-authenticate",exact:true}));
  await waitFor(() => expect(started).toBe(true));
  expect(screen.queryByLabelText("Authorization code or redirect URL")).toBeNull();
});

it("includes Mistral Vibe in subscription options even if the backend capability list omits it", async () => {
  setConnection("http://core.test", "test-token");
  vi.stubGlobal("fetch", vi.fn(async (url: string) => {
    if (url.endsWith("/cli-proxy-login")) {
      return new Response(JSON.stringify({
        available: true,
        providers: [
          { id: "anthropic", name: "Claude Pro/Max" },
          { id: "openai", name: "ChatGPT Plus/Pro" },
          { id: "xai", name: "SuperGrok" },
          { id: "kimi", name: "Kimi Code" },
          { id: "antigravity", name: "Google Antigravity" },
        ],
      }));
    }
    return new Response(JSON.stringify(url.endsWith("/providers") || url.endsWith("/cloud/accounts") ? [] : {}));
  }));
  render(() => <Providers />);
  const add = await screen.findByRole("button", { name: "Add subscription account" });
  await waitFor(() => expect((add as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(add);
  expect(screen.getByRole("radio", { name: /Mistral Vibe/ })).toBeTruthy();
});

it("connects Muse Code through device login and reports an inactive subscription without API fallback", async () => {
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  const calls: { url: string; options?: RequestInit }[] = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    calls.push({url, options});
    const body = url.endsWith("/cli-proxy-login")
      ? options?.method === "POST"
        ? {session_id:"muse-login",auth_url:"https://auth.meta.com/oauth/device/",flow:"device",instructions:"Approve code TEST in your browser."}
        : {available:true,providers:[{id:"muse-code",name:"Muse Code"}]}
      : url.endsWith("/cli-proxy-login/muse-login")
        ? {status:"failed",message:"This Meta account has no active Muse Code subscription."}
        : url.endsWith("/providers") || url.endsWith("/cloud/accounts") ? [] : {};
    return new Response(JSON.stringify(body));
  }));
  render(() => <Providers />);
  const add = await screen.findByRole("button", {name:"Add subscription account"});
  await waitFor(() => expect((add as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(add);
  fireEvent.click(screen.getByRole("radio", {name:/Muse Code/}));
  fireEvent.click(screen.getByRole("button", {name:"Continue in browser"}));
  expect(await screen.findByText("Approve code TEST in your browser.")).toBeTruthy();
  await screen.findByText("This Meta account has no active Muse Code subscription.", {}, {timeout:5000});
  expect(calls.filter(c => c.options?.method === "POST" && c.url.endsWith("/providers"))).toHaveLength(0);
  expect(JSON.parse(calls.find(c => c.options?.method === "POST" && c.url.endsWith("/cli-proxy-login"))!.options!.body as string)).toEqual({provider:"muse-code"});
}, 10000);

it("returns to subscriptions when the selected OpenAI credential cannot be reconnected", async () => {
  setConnection("http://core.test", "test-token");
  const open = vi.spyOn(window, "open").mockReturnValue(null);
  const message = "In Inference, use the connected account under Subscriptions or choose Add subscription account.";
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/cli-proxy-login")) {
      if (options?.method === "POST") {
        expect(JSON.parse(String(options.body))).toEqual({ provider: "openai", provider_id: "reserved" });
        return new Response(JSON.stringify({ code: "unlinked_subscription", error: message }), { status: 409 });
      }
      return new Response(JSON.stringify({available: true, providers: [{id: "openai", name: "OpenAI"}]}));
    }
    const row = { id: "reserved", name: "Reserved OpenAI", provider_type: "openai", enabled: true,
      uses_oauth: true, credential_owner: "cli_proxy", status: { type: "needs_reauth" } };
    return new Response(JSON.stringify(url.endsWith("/providers") ? [row] : url.endsWith("/cloud/accounts") ? [] : {}));
  }));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Reserved OpenAI" }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Reconnect" }));
  expect(await screen.findByText(message)).toBeTruthy();
  expect(screen.queryByRole("button", { name: "Try again" })).toBeNull();
  fireEvent.click(screen.getByText("Close", { selector: "button" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(screen.getByRole("button", { name: "Add subscription account" })).toBeTruthy();
  expect(open).not.toHaveBeenCalled();
});

it("keeps Submit disabled while Core confirms a routed reconnect and says a turned-off account stays off", async () => {
  // Replays prod 1 Dec 2026: the callback is accepted as `completing`, a second click must not
  // resubmit, and polling ends it with Core's note about the turned-off account.
  setConnection("http://core.test", "test-token");
  vi.spyOn(window, "open").mockReturnValue(null);
  let callbacks = 0;
  let confirmed = false;
  const note = "Reconnected. This account is turned off; turn it on in Inference to use it.";
  vi.stubGlobal("fetch", vi.fn(async (url: string, options?: RequestInit) => {
    if (url.endsWith("/cli-proxy-login")) {
      if (options?.method !== "POST") return new Response(JSON.stringify({ available: true, providers: [] }));
      return new Response(JSON.stringify({ session_id: "routed", auth_url: "https://accounts.example.test/o/oauth2", flow: "redirect" }));
    }
    if (url.endsWith("/callback")) { callbacks++; return new Response(JSON.stringify({ status: "completing" })); }
    if (url.endsWith("/cli-proxy-login/routed")) {
      return new Response(JSON.stringify(confirmed ? { status: "completed", message: note } : { status: callbacks ? "completing" : "pending" }));
    }
    const data = url.endsWith("/providers") ? [{ id: "ag-off", provider_type: "antigravity", name: "Antigravity (off)", enabled: false, uses_oauth: true, credential_owner: "cli_proxy", status: { type: "connected" } }]
      : url.endsWith("/cloud/accounts") ? [] : {};
    return new Response(JSON.stringify(data));
  }));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Antigravity (off)", exact: true }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Re-authenticate", exact: true }));
  const input = await screen.findByLabelText("Redirect URL (http://localhost:…)");
  fireEvent.input(input, { target: { value: "http://localhost:51121/oauth-callback?state=s&code=c" } });
  fireEvent.click(screen.getByRole("button", { name: "Submit callback" }));
  const checking = await screen.findByRole("button", { name: "Checking…" });
  expect((checking as HTMLButtonElement).disabled).toBe(true);
  expect(screen.getByRole("status").textContent).toMatch(/Checking the new sign-in/);
  fireEvent.click(checking);
  expect(callbacks).toBe(1);
  confirmed = true;
  expect(await screen.findByText(note, {}, { timeout: 4000 })).toBeTruthy();
  fireEvent.click(screen.getByText("Close", { selector: "button" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
});

it("reads an Antigravity account's usage when it is turned on and when the bulk snapshot lacks it", async () => {
  // Replays prod 1 Dec 2026: after Enable the bulk usage had no entry for the account, and the
  // desktop never asked for it, so the row showed no quota.
  setConnection("http://core.test", "test-token");
  let enabled = false;
  const fetch = vi.fn(async (url: string, options?: RequestInit) => {
    if (options?.method === "PUT") {
      expect(JSON.parse(options.body as string)).toEqual({ enabled: true });
      enabled = true;
      return new Response(JSON.stringify({ id: "ag-off", provider_type: "antigravity", name: "Antigravity (off)", enabled: true }));
    }
    if (url.includes("/providers/ag-off/usage")) {
      return new Response(JSON.stringify({ provider_type: "antigravity", status: "connected",
        antigravity_windows: [{ label: "Gemini · 5h", used_percent: 0 }] }));
    }
    const data = url.endsWith("/providers/usage") ? { entries: {} }
      : url.endsWith("/providers") ? [{ id: "ag-off", provider_type: "antigravity", name: "Antigravity (off)", enabled, uses_oauth: true, credential_owner: "cli_proxy", status: { type: "connected" } }]
      : url.endsWith("/cloud/accounts") ? [] : {};
    return new Response(JSON.stringify(data));
  });
  vi.stubGlobal("fetch", fetch);
  const usageReads = () => fetch.mock.calls.filter(([url]) => String(url).includes("/providers/ag-off/usage"));
  render(() => <Providers />);
  fireEvent.click(await screen.findByRole("button", { name: "Actions for Antigravity (off)", exact: true }));
  await waitFor(() => expect(fetch.mock.calls.some(([url]) => String(url).endsWith("/providers/usage"))).toBe(true));
  expect(usageReads()).toHaveLength(0); // a turned-off account is not probed
  fireEvent.click(screen.getByRole("menuitem", { name: "Enable", exact: true }));
  await waitFor(() => expect(usageReads().some(([url]) => String(url).endsWith("?force=true"))).toBe(true));
});
