import { afterEach, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, within } from "@solidjs/testing-library";
import { createSignal, For } from "solid-js";
import { Select } from "../src/Select";
afterEach(cleanup);
it("shows the requested value even when options arrive after it", async () => {
  const [opts, setOpts] = createSignal<string[]>([]);
  const { container } = render(() => <Select value="sensitive" aria-label="Project"><For each={opts()}>{o => <option value={o}>{o}</option>}</For></Select>);
  setOpts(["critical", "general", "sensitive"]);
  await new Promise(r => setTimeout(r, 0));
  const select = container.querySelector("select")!;
  expect(select.value).toBe("sensitive");
  expect(container.querySelector(".orb-select-label")!.textContent).toBe("sensitive");
});

it("prevents native mousedown popup and survives a same-tick WebKit blur on click", () => {
  const onChange = vi.fn();
  const { container } = render(() => (
    <Select value="" aria-label="Account connection" onChange={e => onChange(e.currentTarget.value)}>
      <option value="">Direct</option>
      <option value="CH">AirVPN · CH</option>
      <option value="DE">AirVPN · DE</option>
    </Select>
  ));
  const select = container.querySelector("select")!;
  fireEvent.pointerDown(select, { button: 0 });
  const md = new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0 });
  select.dispatchEvent(md);
  expect(md.defaultPrevented).toBe(true);
  // WPE WebKit may blur <select> during the same click cycle; keep the popover open.
  fireEvent.blur(select);
  const listbox = screen.getByRole("listbox", { name: "Account connection" });
  expect(listbox).toBeTruthy();
  const ch = within(listbox).getByRole("option", { name: "AirVPN · CH" });
  fireEvent.pointerDown(ch, { button: 0 });
  expect(onChange).toHaveBeenCalledWith("CH");
  expect(screen.queryByRole("listbox", { name: "Account connection" })).toBeNull();
});
