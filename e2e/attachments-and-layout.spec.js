// coverage: docs/TESTING.md
// seed: e2e/seed.spec.ts

import { test, expect } from '@playwright/test';

const sampleFile = {
  name: 'sample-note.txt',
  mimeType: 'text/plain',
  buffer: Buffer.from('small attachment from Playwright\n', 'utf8'),
};

async function uploadSampleFile(page) {
  const chooserPromise = page.waitForEvent('filechooser');
  await page.locator('#attach-btn').click();
  const chooser = await chooserPromise;
  await chooser.setFiles(sampleFile);
}

async function visibleBox(locator, label) {
  await expect(locator, `${label} should be visible`).toBeVisible();
  const box = await locator.boundingBox();
  expect(box, `${label} should have a layout box`).toBeTruthy();
  expect(box.width, `${label} should have width`).toBeGreaterThan(0);
  expect(box.height, `${label} should have height`).toBeGreaterThan(0);
  return box;
}

async function expectMobileLayout(page, size) {
  await page.setViewportSize(size);
  const header = page.locator('#header');
  const messages = page.locator('#messages');
  const composer = page.locator('#input-area');
  const sendButton = page.locator('#send-btn');
  const attachButton = page.locator('#attach-btn');

  const headerBox = await visibleBox(header, `header at ${size.width}x${size.height}`);
  const messagesBox = await visibleBox(messages, `messages at ${size.width}x${size.height}`);
  const composerBox = await visibleBox(composer, `composer at ${size.width}x${size.height}`);
  const attachBox = await visibleBox(attachButton, `attach button at ${size.width}x${size.height}`);
  const sendVisible = await sendButton.isVisible();
  const actionBoxes = [['attach button', attachBox]];
  if (sendVisible) actionBoxes.push(['send button', await visibleBox(sendButton, `send button at ${size.width}x${size.height}`)]);

  expect(headerBox.y, 'header should start inside viewport').toBeGreaterThanOrEqual(0);
  // The scrollport runs under the glass so it can sample scrolling pixels.
  // Padding keeps the first and last message clear of the controls at rest.
  const padding = await messages.evaluate(el => {
    const style = el.ownerDocument.defaultView.getComputedStyle(el);
    return { top: parseFloat(style.paddingTop), bottom: parseFloat(style.paddingBottom) };
  });
  expect(headerBox.y + headerBox.height, 'top of the transcript remains readable').toBeLessThanOrEqual(messagesBox.y + padding.top + 1);
  expect(messagesBox.y + messagesBox.height - padding.bottom, 'last message clears the composer').toBeLessThanOrEqual(composerBox.y + 1);
  expect(composerBox.y + composerBox.height, 'composer should stay inside viewport').toBeLessThanOrEqual(size.height + 1);

  for (const [name, box] of actionBoxes) {
    expect(box.x, `${name} should not be clipped on the left`).toBeGreaterThanOrEqual(0);
    expect(box.y, `${name} should not be clipped at the top`).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width, `${name} should stay inside viewport width`).toBeLessThanOrEqual(size.width + 1);
    expect(box.y + box.height, `${name} should stay inside viewport height`).toBeLessThanOrEqual(size.height + 1);
  }
}

test.describe('P1 文件与移动布局', () => {
  test('Attachments And Responsive Layout', async ({ page }) => {
    // 1. Open the home page with the existing baseURL and wait until #state-label is not offline.
    await page.goto('/');
    await expect(page.locator('#state-label')).not.toHaveText('offline', { timeout: 10000 });
    await expect(page.locator('#msg-input')).toBeVisible();
    await expect(page.locator('#attach-btn')).toBeVisible();
    await expect(page.locator('#send-btn')).toBeHidden();
    await expect(page.locator('#header')).toBeVisible();
    await expect(page.locator('#messages')).toBeAttached();
    await expect(page.locator('#input-area')).toBeVisible();

    // 2. Click #attach-btn, use the file chooser to upload a small text file named sample-note.txt.
    await uploadSampleFile(page);
    const tray = page.locator('#attach-tray');
    await expect(tray).toBeVisible();
    await expect(tray.locator('.attach-chip-name')).toContainText('sample-note.txt');

    // 3. Remove the uploaded attachment using .attach-chip-remove.
    await page.locator('.attach-chip-remove').click();
    await expect.soft(tray).toBeHidden();
    await uploadSampleFile(page);
    await expect(tray).toBeVisible();
    await expect(tray.locator('.attach-chip-name')).toContainText('sample-note.txt');

    // 4. Fill #msg-input and click #send-btn.
    await page.locator('#msg-input').fill('attachment smoke');
    await page.locator('#send-btn').click();
    const userMessage = page.locator('.msg.user').last();
    await expect(userMessage).toContainText('sample-note.txt');
    await expect(userMessage).toContainText('attachment smoke');
    await expect.soft(tray).toBeHidden();
    await expect(page.locator('#state-label')).toHaveText('idle', { timeout: 10000 });

    // Cover phone widths, landscape, a shortened visual viewport, tablet and desktop.
    for (const size of [
      { width: 375, height: 812 },
      { width: 393, height: 852 },
      { width: 430, height: 932 },
      { width: 844, height: 390 },
      { width: 390, height: 520 },
      { width: 768, height: 1024 },
      { width: 1440, height: 900 },
      { width: 1920, height: 1080 },
    ]) {
      await expectMobileLayout(page, size);
    }
  });
});

test.describe('附件入口的模型门控', () => {
  // R-10：模型不收图片时入口就该是禁用的，而不是让用户选完照片、上传完才失败。
  // 判据是可见画面：按钮 disabled 且 title 说明原因。
  test('切到纯文本模型后附件入口禁用并说明原因', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('#state-label')).not.toHaveText('offline', { timeout: 10000 });
    await expect(page.locator('#attach-btn')).toBeEnabled();

    await page.locator('[data-testid="composer-defaults"]').click();
    await expect(page.locator('#session-settings')).toBeVisible();
    // mock 里只有 gpt-5.4-mini 声明为纯文本。
    await page.getByRole('combobox', { name: '模型' }).selectOption('gpt-5.4-mini');
    await expect(page.locator('#model-trigger-text')).toContainText('5.4-Mini');

    await expect(page.locator('#attach-btn')).toBeDisabled();
    await expect(page.locator('#attach-btn')).toHaveAttribute('title', /不接受图片输入/);

    await page.getByRole('combobox', { name: '模型' }).selectOption('gpt-5.6-sol');
    await expect(page.locator('#attach-btn')).toBeEnabled();
  });
});
