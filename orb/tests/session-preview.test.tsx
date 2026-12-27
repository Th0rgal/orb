import { render, screen, fireEvent } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { afterEach, describe, expect, it, vi } from "vitest";
import { SessionPreview, type SessionPreviewData } from "../src/SessionPreview";
import { localSessionGit } from "../src/localAgents";
import { getMission } from "../src/api";
vi.mock("../src/api", async (original) => ({
  ...(await original<typeof import("../src/api")>()),
  getMission: vi.fn().mockResolvedValue({ id: "remote", served_model: null }),
}));
vi.mock("../src/localAgents", () => ({
  localSessionGit: vi
    .fn()
    .mockResolvedValue({ repository: "verity", branch: "feat/preview" }),
}));
const base: SessionPreviewData = {
  id: "a",
  title: "Audit",
  local: true,
  destination: "This computer",
  directory: "/work/verity",
  model: "Opus 5.5",
  harness: "Claude Code",
  effort: "High",
  context: 12,
};
afterEach(() => {
  vi.useRealTimers();
  vi.clearAllMocks();
});
describe("session title preview", () => {
  it("keeps the plan in the title and reveals its progress in session details", () => {
    render(() => <SessionPreview data={base} plan={{
      plan: {requestId:"plan",text:"Review the API before editing",approvedAt:""},
      steps:[{text:"Review API",status:"in_progress"}],completed:0,
      label:"In progress",saveFailed:false,
    }}/>);
    expect(screen.getByRole("button").textContent).toContain("Plan");
    expect(screen.queryByText("Review API")).toBeNull();
    fireEvent.click(screen.getByRole("button"));
    expect(screen.getByText(/Plan · In progress/)).toBeTruthy();
    expect(screen.getByText("Review API",{exact:false})).toBeTruthy();
    expect(screen.getByText("Review the API before editing")).toBeTruthy();
  });
  it("opens after a short hover, fetches local Git once, and remains hoverable", async () => {
    vi.useFakeTimers();
    render(() => <SessionPreview data={base} />);
    const title = screen.getByRole("button", {
      name: "Session details: Audit",
    });
    fireEvent.pointerEnter(title);
    expect(screen.queryByRole("dialog", {name: "Session details"})).toBeNull();
    await vi.advanceTimersByTimeAsync(220);
    expect(screen.getByText("feat/preview")).toBeTruthy();
    expect(screen.getByText("/work/verity")).toBeTruthy();
    expect(screen.getByText(/≈ 12% context/)).toBeTruthy();
    fireEvent.pointerLeave(title);
    fireEvent.mouseEnter(screen.getByRole("dialog", {name: "Session details"}));
    await vi.advanceTimersByTimeAsync(200);
    expect(screen.getByRole("dialog", {name: "Session details"})).toBeTruthy();
    fireEvent.mouseLeave(screen.getByRole("dialog", {name: "Session details"}));
    await vi.advanceTimersByTimeAsync(150);
    expect(screen.queryByRole("dialog", {name: "Session details"})).toBeNull();
    fireEvent.focus(title);
    expect(localSessionGit).toHaveBeenCalledTimes(1);
  });
  it("supports keyboard focus and Escape without triggering parent navigation", () => {
    render(() => <SessionPreview data={base} />);
    const title = screen.getByRole("button");
    fireEvent.focus(title);
    expect(title.getAttribute("aria-describedby")).toBe(
      screen.getByRole("dialog", {name: "Session details"}).id,
    );
    fireEvent.keyDown(title, { key: "Escape" });
    expect(screen.queryByRole("dialog", {name: "Session details"})).toBeNull();
  });
  it("updates context without dismissing and closes when the session changes", () => {
    const [data, setData] = createSignal(base);
    render(() => <SessionPreview data={data()} />);
    fireEvent.focus(screen.getByRole("button"));
    setData({ ...base, context: 20 });
    expect(screen.getByRole("dialog", {name: "Session details"})).toBeTruthy();
    expect(screen.getByText(/≈ 20% context/)).toBeTruthy();
    setData({ ...base, id: "b", title: "Different" });
    expect(screen.queryByRole("dialog", {name: "Session details"})).toBeNull();
  });
  it("does not probe local Git for remote sessions or invent unknown metadata", () => {
    render(() => (
      <SessionPreview
        data={{
          id: "remote",
          title: "Remote",
          local: false,
          destination: "Ashur",
        }}
      />
    ));
    fireEvent.focus(screen.getByRole("button"));
    expect(localSessionGit).not.toHaveBeenCalled();
    expect(screen.getByText("Ashur")).toBeTruthy();
    expect(screen.queryByText(/context/)).toBeNull();
    expect(screen.queryByText("Default model")).toBeNull();
  });
  it("names the model that answered a route, again after it changed", async () => {
    vi.useFakeTimers();
    vi.mocked(getMission)
      .mockResolvedValueOnce({ id: "remote", served_model: "anthropic/claude-opus-5-6" } as never)
      .mockResolvedValueOnce({ id: "remote", served_model: "openai/gpt-6.3-astra" } as never);
    render(() => <SessionPreview data={{ ...base, id: "remote", local: false, model: "Smart (Default)", harness: "Pi", effort: undefined }} />);
    const title = screen.getByRole("button");
    fireEvent.click(title);
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getByText(/Smart \(Default\)/).textContent).toContain("Smart (Default) anthropic/claude-opus-5-6");
    fireEvent.keyDown(title, { key: "Escape" });
    await vi.advanceTimersByTimeAsync(5000);
    fireEvent.click(title);
    await vi.advanceTimersByTimeAsync(0);
    expect(screen.getByText("openai/gpt-6.3-astra")).toBeTruthy();
    expect(screen.queryByText("anthropic/claude-opus-5-6")).toBeNull();
  });
  it("ignores a late Git response from a previously selected session", async () => {
    let resolve!: (value: { repository: string }) => void;
    vi.mocked(localSessionGit).mockImplementationOnce(
      () =>
        new Promise((r) => {
          resolve = r;
        }),
    );
    const [data, setData] = createSignal(base);
    render(() => <SessionPreview data={data()} />);
    fireEvent.focus(screen.getByRole("button"));
    setData({
      id: "remote",
      title: "Remote",
      local: false,
      destination: "Core",
    });
    fireEvent.focus(screen.getByRole("button"));
    resolve({ repository: "stale-repository" });
    await Promise.resolve();
    expect(screen.queryByText("stale-repository")).toBeNull();
  });
});
