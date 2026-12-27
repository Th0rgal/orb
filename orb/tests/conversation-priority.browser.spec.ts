import { expect, test } from '@playwright/test';

for (const colorScheme of ['light', 'dark'] as const) {
  test(`bounded open and reconnect preserve turns, reminders and context (${colorScheme})`, async ({ page }, info) => {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
    const id = 'priority';
    const mission = { id, title: 'Priority conversation', status: 'completed', project: 'test', backend: 'antigravity', history: [], created_at: '', updated_at: '' };
    const answer = { id: 6497, sequence: 6497, event_type: 'assistant_message', content: 'The final response is ready to read.', timestamp: '' };
    const events = [
      { id: 6496, sequence: 6496, event_type: 'user_message', content: 'Initial question', timestamp: '' },
      answer,
      { id: 6498, sequence: 6498, event_type: 'user_message', content: 'Check workers', timestamp: '', metadata: { presentation: 'automatic_reminder' } },
    ];
    let opens = 0, snapshots = 0;
    await page.addInitScript(() => {
      localStorage.setItem('orb.apiUrl', location.origin);
      localStorage.setItem('orb.jwt', 'test');
    });
    await page.route('**/api/**', async route => {
      const url = new URL(route.request().url()), path = url.pathname;
      if (path === '/api/control/stream') return route.fulfill({ contentType: 'text/event-stream', body: '' });
      if (path.endsWith('/snapshot')) snapshots++;
      if (path.endsWith('/open')) {
        const first = opens++ === 0;
        return route.fulfill({ json: { protocol: 1, mission, events: first ? events : events.slice(-1),
          page_max_seq: 6498, max_seq: 6498, has_more: false, queue: [],
          context: { epoch: 1, revision: first ? 2 : 1, used_tokens: first ? 49 : 31, limit_tokens: 100 } } });
      }
      const json = path === '/api/projects' ? { projects: [{ slug: 'test', title: 'test' }] }
        : path === '/api/control/missions' ? [mission]
        : path === `/api/control/missions/${id}` || path.endsWith('/opened') ? mission
        : path.endsWith('/manifest') ? { revision: 1, entries: {} }
        : path.endsWith('/files') ? { entries: [] } : [];
      return route.fulfill({ json });
    });
    await page.goto('/');
    await page.getByRole('button', { name: 'test', exact: true }).click();
    const start = Date.now();
    await page.getByRole('button', { name: 'Priority conversation', exact: true }).click();
    await expect(page.getByText(answer.content, { exact: true })).toBeVisible();
    const answerVisibleMs = Date.now() - start;
    console.log("PRIORITY_FIRST_PAINT", JSON.stringify({ colorScheme, answerVisibleMs }));
    await expect(page.locator('.automatic-reminder')).toHaveCount(1);
    await expect(page.locator('.ctx')).toHaveText('49%');
    await page.evaluate(() => {
      const samples: string[] = [];
      const watch = () => {
        if (document.querySelectorAll('[data-turn-key]').length < 2 ||
            document.querySelectorAll('.automatic-reminder').length !== 1 ||
            document.querySelector('.ctx')?.textContent?.trim() !== '49%' ||
            document.querySelector('[aria-label="Loading conversation activity"]')) samples.push(document.body.innerText);
      };
      new MutationObserver(watch).observe(document.body, { childList: true, subtree: true, characterData: true });
      Object.assign(window, { samples });
      window.dispatchEvent(new CustomEvent('orb:refresh', { detail: { manual: true } }));
    });
    await expect.poll(() => opens).toBeGreaterThan(1);
    await expect(page.getByText('Initial question', { exact: true })).toBeVisible();
    await expect(page.getByText(answer.content, { exact: true })).toHaveCount(1);
    await expect(page.locator('.ctx')).toHaveText('49%');
    expect(await page.evaluate(() => (window as any).samples)).toEqual([]);
    expect(snapshots).toBe(0);
  });
}
