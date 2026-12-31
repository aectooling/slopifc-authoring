@echo off
setlocal
where node.exe >nul 2>&1
if errorlevel 1 (
  echo Install Node.js 22 or later, then open this file again.
  pause
  exit /b 1
)
echo Open the local address below in your browser.
echo Keep this window open while you work. Press Ctrl+C to stop.
node.exe "%~dp0server.mjs"
if errorlevel 1 (
  pause
  exit /b 1
)
