import { cleanup, render, screen, waitFor } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { afterEach, expect, it, vi } from "vitest";
import { MdView } from "../src/Markdown";

const load = vi.hoisted(() => vi.fn(() => { throw new Error("diagram chunk unavailable"); }));
vi.mock("../src/MermaidBlock", load);
afterEach(cleanup);

it("loads the viewer only for diagram fences and retains live, copyable source on chunk failure", async () => {
  const [text, setText] = createSignal("Before\n\n```ts\nconst ordinary = 1;\n```");
  render(() => <MdView text={text()} />);
  expect(screen.getByText("Before")).toBeTruthy();
  expect(load).not.toHaveBeenCalled();
  setText("Before\n\n```mermaid\nflowchart LR\nA-->B");
  await waitFor(() => expect(screen.getByRole("note").textContent).toContain("Showing source"));
  expect(load).toHaveBeenCalledOnce();
  expect(screen.getByText(/A-->B/)).toBeTruthy();
  setText("Before\n\n```mermaid\nflowchart LR\nA-->C\n```\n\nAfter");
  expect(screen.getByText(/A-->C/)).toBeTruthy();
  expect(screen.getByRole("button", { name: "Copy code" })).toBeTruthy();
  expect(screen.getByText("After")).toBeTruthy();
});
