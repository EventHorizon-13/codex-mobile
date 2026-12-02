// coverage: docs/TESTING.md
import { test, expect } from '@playwright/test';

for (const colorScheme of ['light', 'dark']) {
  test(`iOS conversation chrome stays outside the transcript (${colorScheme})`, async ({ page }) => {
    await page.setViewportSize({ width: 393, height: 852 });
    await page.emulateMedia({ colorScheme });
    await page.goto('/');
    await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });
    await expect(page.locator('html')).toHaveClass(/codex-liquid-glass/);
    await expect(page.locator('#header-more')).toBeVisible();
    await page.locator('#header-more').click();
    await expect(page.locator('#workspace-modal')).toBeVisible();
    await page.locator('#workspace-close').click();
    await page.locator('#msg-input').fill('IOS_CHROME_LAYOUT');
    await page.locator('#send-btn').click();
    await expect(page.locator('.msg.user').filter({ hasText: 'IOS_CHROME_LAYOUT' })).toBeVisible({ timeout: 10000 });
    const header = await page.locator('#header').boundingBox();
    const messages = await page.locator('#messages').boundingBox();
    const input = await page.locator('#input-area').boundingBox();
    expect(messages.y).toBeGreaterThanOrEqual(header.y + header.height - 1);
    expect(messages.y + messages.height).toBeLessThanOrEqual(input.y + 1);
    const attach = await page.locator('#attach-btn').boundingBox();
    const defaults = await page.locator('#composer-defaults').boundingBox();
    expect(attach.x + attach.width).toBeLessThanOrEqual(defaults.x + 1);
    await expect(page.locator('body')).toHaveCSS('background-color', colorScheme === 'dark' ? 'rgb(0, 0, 0)' : 'rgb(255, 255, 255)');
  });
}
