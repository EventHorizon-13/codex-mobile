// coverage: docs/TESTING.md
import { test, expect } from '@playwright/test';

test.describe('Glisse Liquid Glass', () => {
  for (const colorScheme of ['light', 'dark']) {
    test(`real material, existing controls and sheets (${colorScheme})`, async ({ page }) => {
      await page.emulateMedia({ colorScheme });
      await page.goto('/');
      await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });
      await expect(page.locator('#header > .codex-glass-mount > .lg-glass')).toHaveCount(1);
      await expect(page.locator('#msg-input-container')).toHaveAttribute('data-codex-glass-ready', '');
      await expect(page.locator('img[data-glisse-backdrop]')).toHaveCount(1);
      const layer = page.locator('#header > .codex-glass-mount > .lg-glass');
      await expect(layer).toHaveCSS('pointer-events', 'none');
      await page.locator('#menu-btn').click();
      await expect(page.locator('#drawer')).toHaveClass(/open/);
      await page.locator('#btn-general-settings').click();
      await expect(page.locator('#settings-sheet')).toBeVisible();
      await expect(page.locator('#settings-sheet > .codex-glass-mount > .lg-glass')).toHaveCount(1);
      await page.locator('#settings-sheet-close').click();
      await expect(page.locator('#settings-sheet')).toBeHidden();
      await page.locator('#msg-input').fill('GLISSE_EXISTING_COMPOSER');
      await page.locator('#send-btn').click();
      await expect(page.locator('.msg.user').filter({ hasText: 'GLISSE_EXISTING_COMPOSER' })).toBeVisible({ timeout: 10000 });
    });
  }

  test('missing optional material bundle preserves working native UI', async ({ page }) => {
    await page.route('**/vendor/glisse-ui.min.js', route => route.abort());
    await page.goto('/');
    await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });
    await expect(page.locator('#header')).not.toHaveAttribute('data-codex-glass-ready', '');
    await page.locator('#menu-btn').click();
    await expect(page.locator('#drawer')).toHaveClass(/open/);
    await page.locator('#drawer-close').click();
    await page.locator('#msg-input').fill('GLISSE_FALLBACK');
    await page.locator('#send-btn').click();
    await expect(page.locator('.msg.user').filter({ hasText: 'GLISSE_FALLBACK' })).toBeVisible({ timeout: 10000 });
  });
});
