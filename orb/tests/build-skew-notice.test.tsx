import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, describe, expect, it, vi } from "vitest";
import { api } from "../src/api";
import { BuildSkewNotice, CLIENT_STAMP } from "../src/BuildSkewNotice";

vi.mock("../src/api", async () => {
  const { createSignal } = await import("solid-js");
  const [connectionVersion] = createSignal(0);
  return { api: vi.fn(), connectionVersion, isConnected: () => true };
});

const apiMock = vi.mocked(api);
afterEach(() => { apiMock.mockReset(); });

describe("BuildSkewNotice (docs/specs/version-skew.md)", () => {
  it("shows a quiet title-bar note when Core is far ahead, and hides it on dismiss", async () => {
    // Pin the client stamp: test builds carry whatever git said.
    Object.assign(CLIENT_STAMP, { sha: "3a8abb76d", time: 1764500000, commits: 2353 });
    apiMock.mockResolvedValue({ status: "ok", build: "f4b5c4668aa0e3d1", build_time: 1764507200, build_commits: 2359 });
    render(() => <BuildSkewNotice />);
    const note = await screen.findByRole("status");
    expect(note.textContent).toContain("6 commits behind server");
    expect(note.getAttribute("title")).toBe("This app is 6 commits behind Orb on the server. Update it to get the latest fixes.");
    expect(apiMock).toHaveBeenCalledWith("/api/health?client_build=3a8abb76d");
    fireEvent.click(screen.getByRole("button", { name: "Dismiss update notice" }));
    await waitFor(() => expect(screen.queryByRole("status")).toBeNull());
  });

  it("a bundle without a commit count uses Core's count of how far behind it is (Nix desktop, 30 Nov)", async () => {
    Object.assign(CLIENT_STAMP, { sha: "684693F57", time: 1764528000, commits: null });
    apiMock.mockResolvedValue({ status: "ok", build: "3bd0d67a5aa0", build_time: 1764540000, build_commits: 6123, client_commits_behind: 15 });
    render(() => <BuildSkewNotice />);
    const note = await screen.findByRole("status");
    expect(apiMock).toHaveBeenCalledWith("/api/health?client_build=684693f57");
    expect(note.textContent).toContain("15 commits behind server");
  });

  it("a dev bundle does not ask Core about its build", async () => {
    Object.assign(CLIENT_STAMP, { sha: "dev", time: null, commits: null });
    apiMock.mockResolvedValue({ status: "ok", build: "3bd0d67a5aa0" });
    render(() => <BuildSkewNotice />);
    await waitFor(() => expect(apiMock).toHaveBeenCalledWith("/api/health"));
    expect(screen.queryByRole("status")).toBeNull();
  });

  it("stays silent when Core reports the same build or nothing", async () => {
    Object.assign(CLIENT_STAMP, { sha: "f4b5c4668", time: 1764500000, commits: 2359 });
    apiMock.mockResolvedValue({ status: "ok", build: "f4b5c4668aa0e3d1", build_time: 1764600000, build_commits: 2400 });
    render(() => <BuildSkewNotice />);
    await waitFor(() => expect(apiMock).toHaveBeenCalled());
    expect(screen.queryByRole("status")).toBeNull();
  });
});
