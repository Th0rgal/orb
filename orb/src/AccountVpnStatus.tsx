import { For, Show } from "solid-js";
import type { AccountVpnView } from "./accountVpn";

export function AccountVpnStatus(p: { view: AccountVpnView }) {
  return <Show when={p.view.status}>
    <div role="status" classList={{ "s-row-desc": p.view.exits.length > 0 }}>
      <Show when={p.view.exits.length} fallback={p.view.status}>
        <ul class="p-vpn-exits" role="list" aria-label="Verified exit addresses">
          <For each={p.view.exits}>{address => <li>{address}</li>}</For>
        </ul>
      </Show>
    </div>
  </Show>;
}
