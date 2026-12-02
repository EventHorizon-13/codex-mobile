// coverage: docs/TESTING.md
import { test, expect } from '@playwright/test';

test.describe('Glisse Liquid Glass', () => {
  for (const colorScheme of ['light', 'dark']) {
    test(`real material, existing controls and sheets (${colorScheme})`, async ({ page, browserName }) => {
      await page.emulateMedia({ colorScheme });
      await page.goto('/');
      await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });
      await expect(page.getByRole('toolbar', { name: '会话导航' })).toHaveCount(1);
      await expect(page.locator('#menu-btn')).toHaveClass(/lg-button/);
      await expect(page.locator('img.codex-glass-backdrop')).toHaveCount(1);
      if (browserName === 'webkit') await expect(page.locator('img[data-glisse-backdrop]')).toHaveCount(1);
      const layer = page.locator('#msg-input-container > .codex-glass-mount > .lg-glass');
      await expect(layer).toHaveCSS('pointer-events', 'none');
      await page.locator('#menu-btn').click();
      await expect(page.locator('#drawer')).toHaveClass(/open/);
      await page.locator('#btn-general-settings').click();
      await expect(page.locator('#settings-sheet')).toBeVisible();
      await expect(page.locator('dialog.lg-sheet[open] #settings-sheet')).toBeVisible();
      await page.locator('#settings-sheet-close').click();
      await expect(page.locator('#settings-sheet')).toBeHidden();
      await page.locator('#msg-input').fill('GLISSE_EXISTING_COMPOSER');
      await page.locator('#send-btn').click();
      await expect(page.locator('.msg.user').filter({ hasText: 'GLISSE_EXISTING_COMPOSER' })).toBeVisible({ timeout: 10000 });
    });
  }

  test('Escape dismisses the sheet and restores composer focus', async ({ page }) => {
    await page.goto('/');
    const trigger = page.getByTestId('composer-defaults');
    await trigger.click();
    await expect(page.locator('dialog.lg-sheet[open] #session-settings')).toBeVisible();
    await expect(page.getByRole('combobox', { name: '模型' })).toBeVisible();
    const effort = page.getByRole('radiogroup', { name: '思考强度' });
    await expect(effort).toBeVisible();
    const clipped = await effort.evaluate(el => {
      const container = el.closest('#session-settings-body').getBoundingClientRect();
      return [...el.querySelectorAll('[role=radio]')].some(option => {
        const box = option.getBoundingClientRect();
        return box.left < container.left - 1 || box.right > container.right + 1;
      });
    });
    expect(clipped).toBe(false);
    await page.keyboard.press('Escape');
    await expect(page.locator('dialog.lg-sheet[open]')).toHaveCount(0);
    await expect(trigger).toBeFocused();
  });

  test('the system reduced-transparency preference removes the backdrop', async ({ page, browserName }) => {
    test.skip(browserName !== 'chromium', 'Playwright exposes this media override through Chromium CDP');
    const session = await page.context().newCDPSession(page);
    await session.send('Emulation.setEmulatedMedia', {
      features: [{ name: 'prefers-reduced-transparency', value: 'reduce' }],
    });
    await page.goto('/');
    await expect(page.getByRole('toolbar', { name: '会话导航' })).toBeVisible();
    await expect(page.locator('.codex-glass-backdrop')).toHaveCSS('visibility', 'hidden');
    await expect(page.locator('#header-context')).toHaveCSS('backdrop-filter', 'none');
  });

  test('missing optional material bundle preserves working native UI', async ({ page }) => {
    await page.route('**/vendor/glisse-ui.min.js', route => route.abort());
    await page.goto('/');
    await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });
    await expect(page.locator('html')).not.toHaveClass(/codex-liquid-glass/);
    await expect(page.locator('#menu-btn')).not.toHaveClass(/lg-button/);
    await page.locator('#menu-btn').click();
    await expect(page.locator('#drawer')).toHaveClass(/open/);
    await page.locator('#drawer-close').click();
    await page.locator('#msg-input').fill('GLISSE_FALLBACK');
    await page.locator('#send-btn').click();
    await expect(page.locator('.msg.user').filter({ hasText: 'GLISSE_FALLBACK' })).toBeVisible({ timeout: 10000 });
  });
});
