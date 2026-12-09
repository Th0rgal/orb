import { expect, test } from '@playwright/test';

test('Inference preserves reading position and keeps its last provider reachable after resizing', async ({ page }) => {
  await page.addInitScript(() => {
    localStorage.setItem('orb.apiUrl', location.origin);
    localStorage.setItem('orb.jwt', 'test');
  });
  const accounts = Array.from({ length: 32 }, (_, i) => ({
    id: `key-${i}`, name: `Resize provider ${String(i).padStart(2, '0')}`,
    provider_type: 'openai-compatible', uses_oauth: false, status: { type: 'connected' },
  }));
  await page.route('**/api/**', route => {
    const path = new URL(route.request().url()).pathname;
    if (path === '/api/control/stream') return route.fulfill({ contentType: 'text/event-stream', body: '' });
    const data = path === '/api/ai/providers' ? accounts : path === '/api/ai/providers/usage' ? { entries: {} }
      : path === '/api/projects' ? { projects: [] } : [];
    return route.fulfill({ json: data });
  });
  await page.goto('/');
  await page.getByRole('button', { name: 'Inference', exact: true }).click();
  const scroller = page.locator('main .page');
  const providers = scroller.locator('.p-acc-btn').filter({ hasText: 'Resize provider' });
  await expect(providers).toHaveCount(accounts.length);
  await expect(scroller.getByRole('heading', { name: 'Inference', exact: true })).toBeInViewport();
  const gap = () => scroller.evaluate(el => el.scrollHeight - el.clientHeight - el.scrollTop);
  const atBottom = async () => {
    await expect.poll(gap).toBeLessThanOrEqual(2);
    await expect(providers.last()).toBeInViewport({ ratio: 1 });
  };
  const resized = async (width: number, height: number) => {
    await page.setViewportSize({ width, height });
    // ResizeObserver and follower writes can run in successive animation frames.
    await page.evaluate(() => new Promise<void>(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    const bounds = await scroller.boundingBox();
    expect(Math.abs(bounds!.y + bounds!.height - height)).toBeLessThanOrEqual(2);
  };

  await scroller.hover();
  await page.mouse.wheel(0, 10000);
  await atBottom();
  await resized(850, 530);
  await atBottom();
  await resized(1160, 760);
  await atBottom();

  await scroller.hover();
  await page.mouse.wheel(0, -850);
  await expect.poll(gap).toBeGreaterThan(500);
  const anchor = await scroller.evaluate(el => {
    const y = el.getBoundingClientRect().top + 8;
    const row = [...el.querySelectorAll('.p-acc-btn')].find(row => row.getBoundingClientRect().bottom > y);
    if (!row) throw new Error('Expected a partially visible provider at the top');
    return { title: row.querySelector('.s-row-title')!.textContent!, y: row.getBoundingClientRect().top };
  });
  const readingRow = providers.filter({ hasText: anchor.title });
  await resized(940, 510);
  await expect.poll(async () => Math.abs((await readingRow.boundingBox())!.y - anchor.y)).toBeLessThanOrEqual(2);

  const dragToBottom = async (resizeWhileDragging: boolean) => {
    let bounds = (await scroller.boundingBox())!;
    await page.mouse.move(bounds.x + bounds.width - 6, bounds.y + bounds.height / 2);
    const thumb = page.locator('.transcript-scroll-thumb');
    await expect(thumb).toBeVisible();
    const handle = (await thumb.boundingBox())!;
    const startX = handle.x + handle.width / 2;
    const startY = handle.y + handle.height / 2;
    await page.mouse.move(startX, startY);
    await page.mouse.down();
    if (resizeWhileDragging) {
      await page.mouse.move(startX, startY + 12, { steps: 3 });
      await resized(940, 640);
      await expect(thumb).toHaveClass(/dragging/);
      bounds = (await scroller.boundingBox())!;
    }
    await page.mouse.move(bounds.x + bounds.width - 6, bounds.y + bounds.height - 1, { steps: 8 });
    await page.mouse.up();
    await expect.poll(gap).toBeLessThanOrEqual(2);
  };
  await dragToBottom(true);
  await atBottom();

  const last = providers.last();
  const headingY = (await last.boundingBox())!.y;
  await last.click();
  await expect(last).toHaveAttribute('aria-expanded', 'true');
  await expect.poll(async () => Math.abs((await last.boundingBox())!.y - headingY)).toBeLessThanOrEqual(2);
  await dragToBottom(false);
  await expect(scroller.locator('.p-acc-body').last()).toBeInViewport({ ratio: 1 });
});
