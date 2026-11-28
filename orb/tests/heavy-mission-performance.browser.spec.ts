import {test, expect, type Browser, type Page} from '@playwright/test';
import {startCore, JWT} from './appPerfCore';
test.setTimeout(180000);
// ~3000 events, 7.7 MB: big tool outputs like the prod mission 26f2518c.
function heavy() {
 const out: Record<string, unknown>[] = []; let seq = 0;
 const push = (event_type: string, content: string, extra: Record<string, unknown> = {}) => { seq++; out.push({id: seq, sequence: seq, event_id: `e${seq}`, event_type, content, timestamp: new Date(Date.UTC(2026, 9, 20) + seq * 1000).toISOString(), ...extra}); };
 for (let t = 0; t < 40; t++) {
  push('user_message', `Turn ${t}: keep going.`);
  for (let k = 0; k < 36; k++) { const id = `c${t}-${k}`; push('tool_call', JSON.stringify({command: `cat src/file_${k}.rs`}), {tool_call_id: id, tool_name: 'Bash'}); push('tool_result', `line ${k} of a large file with some code in it\n`.repeat(k % 6 === 0 ? 400 : 40), {tool_call_id: id, tool_name: 'Bash'}); }
  push('assistant_message', `## Turn ${t}\n\nDone with step ${t}.`);
 }
 return out;
}

const EVENTS_KEY = '/api/control/missions/:id/events';

async function openHeavy(
 browser: Browser,
 contextOptions: {baseURL?: string; viewport?: {width: number; height: number} | null},
 events: Record<string, unknown>[],
 mode: 'full' | 'max_payload',
 afterOpen?: (page: Page, measured: {ms: number; kb: number; pages: number}) => Promise<void>,
) {
 const core = await startCore(events);
 const context = await browser.newContext(contextOptions);
 try {
  const page = await context.newPage();
  await page.route('**/events?**', route => {
   const u = new URL(route.request().url());
   if (mode === 'full') u.searchParams.delete('max_payload');
   return route.continue({url: u.toString()});
  });
  await page.addInitScript(a => { localStorage.setItem('orb.apiUrl', a.url); localStorage.setItem('orb.jwt', a.jwt); }, {url: core.url, jwt: JWT});
  const t0 = Date.now();
  await page.goto('/');
  await page.getByRole('button', {name: 'Project 0', exact: true}).click();
  await page.locator('button.row.agent').filter({hasText: 'Long mission'}).first().click();
  await expect(page.getByText('Turn 39', {exact: true})).toBeVisible({timeout: 60000});
  const firstRender = Date.now() - t0;
  await page.waitForTimeout(2000);
  const bytes = core.bytes.get(EVENTS_KEY) ?? 0;
  const pages = core.counts.get(EVENTS_KEY) ?? 0;
  const measured = {ms: firstRender, kb: bytes / 1024, pages};
  console.log('HEAVY', mode, 'first_render_ms', firstRender, 'event_kb', Math.round(measured.kb), 'pages', pages);
  if (afterOpen) await afterOpen(page, measured);
  return measured;
 } finally {
  await context.close();
  await core.close();
 }
}

test('heavy mission open (full vs max_payload)', async ({browser, baseURL, viewport}) => {
 const events = heavy();
 const contextOptions = {baseURL, viewport};
 const full = await openHeavy(browser, contextOptions, events, 'full');
 expect(full.pages).toBeGreaterThan(0);
 expect(full.kb).toBeGreaterThan(0);
 await openHeavy(browser, contextOptions, events, 'max_payload', async (page, maxPayload) => {
  expect(maxPayload.pages).toBeGreaterThan(0);
  // Shortened rows: far fewer bytes, and an opened row shows its whole output.
  expect(maxPayload.kb).toBeLessThan(full.kb * 0.6);
  await page.locator('.st-work-head').last().click();
  await page.locator('.st-tool-head').filter({hasText: 'file_0.rs'}).last().click();
  const detail = page.locator('.st-tool-detail').last();
  await expect(detail).toContainText('line 0 of a large file');
  await expect(detail).not.toContainText('bytes omitted');
 });
});
