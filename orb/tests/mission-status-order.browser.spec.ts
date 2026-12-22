import {test, expect} from '@playwright/test';
import {startCore, JWT, LONG} from './appPerfCore';

for (const goal of [false, true]) {
 test(`stale status cannot move the conversation or toggle controls (goal=${goal})`, async ({page}) => {
  const version = {run_generation: 163, state_revision: 329};
  const core = await startCore(undefined, 0, {
   mission: {...version, status:'awaiting_user', terminal_reason:'awaiting_wakeup', goal_mode:goal,
    placement_kind:'remote', tags:goal ? [] : ['remote-node:worker'],
    remote_job:{node_id:'worker', phase:'finished', node_state:'succeeded'}, continuation:{count:1,items:[]}},
   automations:[{active:true,trigger:{type:'interval',seconds:2100},stop_policy:{type:'after_first_fire'},created_at:new Date().toISOString()}],
  });
  try {
   await page.addInitScript(a => {
    localStorage.setItem('orb.apiUrl', a.url);
    localStorage.setItem('orb.jwt', a.jwt);
   }, {url:core.url, jwt:JWT});
   await page.goto('/');
   await page.getByRole('button',{name:'Project 0',exact:true}).click();
   await page.locator('button.row.agent').filter({hasText:'Long mission'}).first().click();
   await expect(page.getByText('Step 59',{exact:true})).toBeVisible();
   const dock = page.locator('.mission-slot:not([hidden]) .dock');
   await expect(dock.locator('.next-reminder')).toBeVisible();
   if (goal) await expect(dock.locator('.remote-goal-status')).toHaveText('Goal waiting for scheduled wakeup');
   await page.evaluate(async () => { await document.fonts.ready; });
   await dock.evaluate(el => {
    const scroll = el.parentElement!.querySelector('.scroll')!;
    const sample = () => JSON.stringify([scroll.scrollTop, scroll.scrollHeight,
     el.querySelector('.remote-goal-status')?.textContent,
     el.querySelector('.next-reminder')?.getBoundingClientRect().bottom,
     !!el.querySelector('.send.stop')]);
    const changes = new Set([sample()]);
    const frame = () => { changes.add(sample()); requestAnimationFrame(frame); };
    requestAnimationFrame(frame);
    Object.assign(window, {statusSamples:changes});
   });
   for (let i=0;i<20;i++) {
    core.push('mission_status_changed',{mission_id:LONG,...version,state_revision:i%2?329:328,
     status:i%2?'awaiting_user':'active',reason:i%2?'awaiting_wakeup':null});
    await page.waitForTimeout(65);
   }
   expect(await page.evaluate(() => Array.from((window as any).statusSamples))).toHaveLength(1);
   // Progress witness: rejecting every notice would also make the stale trace pass.
   core.push('mission_status_changed',{mission_id:LONG,...version,state_revision:330,status:'active'});
   await expect(dock.locator('.next-reminder')).toHaveCount(0);
   await expect(dock.locator('.send.stop')).toBeVisible();
   if (goal) await expect(dock.locator('.remote-goal-status')).toHaveText('Goal in progress');
  } finally { await core.close(); }
 });
}
