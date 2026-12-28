const { chromium } = require("playwright-core");
module.exports = () =>
  chromium.launch({
    executablePath: process.env.CHROMIUM,
    headless: true,
    args: [
      "--enable-unsafe-swiftshader",
      "--use-angle=swiftshader",
      "--enable-webgl",
    ],
  });
