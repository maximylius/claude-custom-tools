const { chromium } = require('playwright');
const path = require('path');

(async () => {
  const userDataDir = path.join(__dirname, 'claude_profile');

  try {
    const browser = await chromium.launchPersistentContext(userDataDir, {
      headless: true,
      channel: 'chrome',
      viewport: { width: 1920, height: 1080 },
      userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
      args: [
        '--disable-blink-features=AutomationControlled',
        '--no-sandbox',
        '--disable-infobars'
      ]
    });

    const page = await browser.newPage();

    await page.goto('https://claude.ai/settings/usage', {
      waitUntil: 'networkidle',
      timeout: 60000
    });

    if (page.url().includes('login')) {
      process.exit(1);
    }

    const usageSelector = 'p:has-text("% used")';
    const resetSelector = 'p:has-text("Resets in")';

    // Usage % is always required
    await page.waitForSelector(usageSelector, { timeout: 30000 });
    const usageText = await page.innerText(usageSelector);
    const usageMatch = usageText.match(/(\d+)/);
    const usageValue = usageMatch ? usageMatch[1] : "??";

    // Reset timer may be absent — "Starts when a message is sent" appears instead.
    // Both elements load together with usage %, so no waiting needed — check immediately.
    let totalMinutes;
    const resetEl = await page.$(resetSelector);
    if (resetEl) {
      const resetText = await resetEl.innerText();
      const hoursMatch = resetText.match(/(\d+)\s*hr/);
      const minsMatch  = resetText.match(/(\d+)\s*min/);
      const hours   = hoursMatch ? parseInt(hoursMatch[1]) : 0;
      const minutes = minsMatch  ? parseInt(minsMatch[1])  : 0;
      totalMinutes  = (hours * 60) + minutes;
    } else {
      // "Starts when a message is sent" — no active reset window
      totalMinutes = -1;
    }

    process.stdout.write(`${usageValue};${totalMinutes}`);

    await browser.close();
  } catch (error) {
    process.exit(1);
  }
})();
