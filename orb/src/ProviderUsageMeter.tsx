import {Show} from 'solid-js';
import './providerUsage.css';
import {formatQuotaReset, quotaLevel} from './providerUsage';

/** Shared quota presentation. Missing/invalid usage is never rendered as zero. */
export function ProviderUsageMeter(p:{label:string;usedPct:number;reset?:string|number|null;valueText?:string}) {
 const reset = () => formatQuotaReset(p.reset);
 const valid=()=>Number.isFinite(p.usedPct);
 const pct=()=>Math.max(0,Math.min(100,Math.round(p.usedPct)));
 const level=()=>quotaLevel(p.usedPct/100);
 return <Show when={valid()}><div class="provider-usage-meter">
  <div class={`provider-usage-heading ${level()}`}><span class="provider-usage-caption"><span>{p.label==='7d'?'Weekly':p.label}</span><Show when={reset()}>{text => <span class="provider-usage-reset">{text()}</span>}</Show></span><span>{p.valueText ?? `${pct()}% used`}</span></div>
  <div class="p-bar" role="progressbar" aria-label={`${p.label} usage`} aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct()} aria-valuetext={`${p.valueText ?? `${pct()}% used`}${level()==='exhausted'?', exhausted':level()==='warning'?', almost used':''}`}>
   <div class={`p-bar-fill ${level()}`} style={{width:`${pct()}%`}}/>
  </div>
 </div></Show>;
}

/** One window with its usage and the provider-reported reset time. */
export function ProviderUsageChip(p:{label:string;usedPct:number;reset?:string|number|null;hint?:string}) {
 const pct=()=>Math.max(0,Math.min(100,Math.round(p.usedPct)));
 const level=()=>quotaLevel(p.usedPct/100);
 const label=()=>p.label==='7d'?'Weekly':p.label;
 const detail=()=>p.hint ?? formatQuotaReset(p.reset);
 return <Show when={Number.isFinite(p.usedPct)}><span class={`provider-usage-chip ${level()}`} title={[`${label()}: ${pct()}% used`, detail()].filter(Boolean).join(" · ")}>
  <span class="provider-usage-chip-label">{label()}</span>
  <span class="p-bar" role="progressbar" aria-label={`${p.label} usage`} aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct()} aria-valuetext={`${pct()}% used${level()==='exhausted'?', exhausted':level()==='warning'?', almost used':''}`}><span class={`p-bar-fill ${level()}`} style={{width:`${pct()}%`}}/></span>
  <span class="provider-usage-chip-pct">{pct()}% used</span>
  <Show when={detail()}>{text => <span class="provider-usage-chip-reset">{text()}</span>}</Show>
 </span></Show>;
}
