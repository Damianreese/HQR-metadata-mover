@echo off
title Metadata Mover (Demo)
rem Opens HQR Metadata Mover in demo mode: a made-up company's orgs and changes. Nothing is sent to Salesforce.
rem It runs at http://localhost:8780/, so it can run next to the real app; open that address in any browser too.
rem Demo packages and the log go in .dev-data\demo, apart from your real ones.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1" -Demo -Port 8780 -DataDir "%~dp0.dev-data\demo" %*
pause
