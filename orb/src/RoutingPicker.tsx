import { Popover } from "./Popover";
import { ChevronDown } from "./icons";
import { For, Show, createMemo, createSignal, createUniqueId } from "solid-js";

export function RoutingPicker(p: { label: string; value: string; displayValue?: string; options: { id: string; name: string; detail?: string }[]; onInput: (value: string) => void }) {
  const id = createUniqueId();
  let host!: HTMLDivElement;
  const show = () => setOpen(true);
  const [open, setOpen] = createSignal(false);
  const [active, setActive] = createSignal(-1);
  const uniqueOptions = createMemo(() => [...new Map(p.options.map(o => [o.id, o])).values()]);
  const [editing, setEditing] = createSignal(false);
  const matches = createMemo(() => uniqueOptions().filter(o => !editing() || `${o.name} ${o.id}`.toLowerCase().includes(p.value.toLowerCase())).slice(0, 30));
  const choose = (value: string) => { p.onInput(value); setEditing(false); setOpen(false); setActive(-1); };
  let input!: HTMLInputElement;
  // Leave the field first: an input method commits its pending text ("infis") when the field loses
  // focus, which used to land after the choice and overwrite it. Then apply the choice.
  const pick = (value: string) => { input.blur(); choose(value); };
  return <div class="routing-picker" ref={host}>
    <input ref={input} class="s-input" role="combobox" autocapitalize="off" autocorrect="off" spellcheck={false} aria-label={p.label} aria-autocomplete="list" aria-expanded={open()} aria-controls={id}
      aria-activedescendant={open() && active() >= 0 ? `${id}-${active()}` : undefined} value={editing() ? p.value : (p.displayValue ?? p.value)}
      onFocus={() => { show(); setActive(-1); }} onBlur={() => { setOpen(false); setEditing(false); }}
      onInput={e => { const value = e.currentTarget.value; setEditing(true); p.onInput(value); show(); setActive(-1); }}
      onKeyDown={e => {
        if (e.isComposing) return;
        if (e.key === "Escape" && open()) { e.preventDefault(); e.stopPropagation(); setOpen(false); }
        if (["ArrowDown", "ArrowUp"].includes(e.key) && matches().length) { e.preventDefault(); show(); setActive(i => ((i < 0 && e.key === "ArrowUp" ? 0 : i) + (e.key === "ArrowDown" ? 1 : matches().length - 1) + matches().length) % matches().length); document.getElementById(`${id}-${active()}`)?.scrollIntoView?.({ block: "nearest" }); }
        if (e.key === "Enter" && open() && active() >= 0 && matches()[active()]) { e.preventDefault(); choose(matches()[active()].id); }
      }} />
    <span class="orb-select-arrows" aria-hidden="true"><ChevronDown size={10}/><ChevronDown size={10}/></span>
    <Show when={open()}>
      <Popover anchor={host} trap={false} width="anchor" onClose={() => setOpen(false)} class="routing-picker-list orb-options" role="listbox" id={id} label={`${p.label} suggestions`}>
        <For each={matches()}>{(o, i) => <div role="option" id={`${id}-${i()}`} aria-selected={p.value === o.id} data-active={active() === i()} class="routing-picker-option"
          onPointerDown={e => { e.preventDefault(); e.stopPropagation(); if (typeof e.button !== "number" || e.button === 0) pick(o.id); }}
          onMouseDown={e => e.preventDefault()} onClick={() => pick(o.id)}>
          <span title={o.id}>{o.name || o.id}</span><Show when={o.detail || (o.name && o.name !== o.id)}><small>{o.name && o.name !== o.id ? `${o.id}${o.detail ? " · " : ""}` : ""}{o.detail}</small></Show>
        </div>}</For>
      <Show when={!matches().length}><p class="picker-state" role="status">{p.options.length ? "No results" : "No options available"}</p></Show></Popover>
    </Show>
  </div>;
}
