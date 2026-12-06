import { render, fireEvent, screen, cleanup, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { Transcript, UserTurn, buildTranscript } from "../src/Transcript";
import { storedToStream } from "../src/stream";
afterEach(cleanup);
it("double-click edits a draft and reuses it without changing the historic prompt", async () => {
  const reuse = vi.fn().mockResolvedValue(true);
  render(() => <UserTurn text="Original prompt" onSend={reuse} />);
  fireEvent.dblClick(screen.getByText("Original prompt"));
  const editor = screen.getByRole("textbox", { name: "Edit prompt text" });
  fireEvent.input(editor, { target: { value: "Updated prompt" } });
  fireEvent.click(screen.getByRole("button", { name: "Send again" }));
  expect(reuse).toHaveBeenCalledWith("Updated prompt");
  await waitFor(() => expect(screen.queryByRole("textbox")).toBeNull());
  expect(screen.getByText("Original prompt")).toBeTruthy();
});
it("escape cancels without submitting", () => {
  const reuse = vi.fn().mockResolvedValue(true);
  render(() => <UserTurn text="Keep this" onSend={reuse} />);
  fireEvent.click(screen.getByRole("button", { name: "Edit prompt" }));
  fireEvent.keyDown(screen.getByRole("textbox"), { key: "Escape" });
  expect(reuse).not.toHaveBeenCalled();
  expect(screen.queryByRole("textbox")).toBeNull();
});
it("awaits dispatch, disables duplicate sends and preserves the draft on failure", async () => {
  let reject!: (e: Error) => void;
  const send = vi.fn(() => new Promise<boolean>((_, r) => { reject = r; }));
  render(() => <UserTurn text="Original" onSend={send} />);
  fireEvent.click(screen.getByRole("button", {name:"Edit prompt"}));
  fireEvent.input(screen.getByRole("textbox"), {target:{value:"Retry me"}});
  fireEvent.click(screen.getByRole("button", {name:"Send again"}));
  expect(screen.queryByRole("textbox")).toBeNull();
  fireEvent.click(screen.getByRole("button", {name:"Edit prompt"}));
  expect(screen.queryByRole("textbox")).toBeNull();
  expect(send).toHaveBeenCalledTimes(1);
  reject(new Error("Network unavailable"));
  await screen.findByText("Network unavailable");
  expect(screen.getByRole("textbox")).toHaveProperty("value","Retry me");
  expect(screen.getByRole("button", {name:"Send again"})).toHaveProperty("disabled",false);
});
it("supports Ctrl+Enter and keeps declined sends editable", async () => {
  const send=vi.fn().mockResolvedValue(false);
  const {container}=render(() => <UserTurn text="Original" onSend={send} />);
  fireEvent.click(screen.getByRole("button", {name:"Edit prompt"}));
  expect(container.querySelector('.user.editing')).toBeTruthy();
  fireEvent.keyDown(screen.getByRole("textbox"), {key:"Enter",ctrlKey:true});
  await screen.findByText("The message was not sent. Your draft is kept; try again.");
  expect(send).toHaveBeenCalledWith("Original");
  expect(screen.getByRole("textbox")).toHaveProperty("value","Original");
});
it("falls back to seq:<sequence> when editing an initial prompt without event_id", async () => {
  const onSend = vi.fn().mockResolvedValue(true);
  const ev = storedToStream({
    id: 42,
    event_id: null,
    mission_id: "m-1",
    sequence: 1,
    event_type: "user_message",
    timestamp: "2026-12-06T12:00:00Z",
    content: "Initial prompt without event_id",
    metadata: {},
  });
  const items = buildTranscript(ev ? [ev] : []);
  render(() => <Transcript items={items} onSend={onSend} />);
  fireEvent.click(screen.getByText("Initial prompt without event_id"), { detail: 2 });
  const editor = screen.getByRole("textbox", { name: "Edit prompt text" });
  fireEvent.input(editor, { target: { value: "Restarted from seq 1" } });
  fireEvent.click(screen.getByRole("button", { name: "Send again" }));
  expect(onSend).toHaveBeenCalledWith("Restarted from seq 1", "seq:1");
  await waitFor(() => expect(screen.queryByRole("textbox")).toBeNull());
});
