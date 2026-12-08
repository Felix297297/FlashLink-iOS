@echo off
chcp 65001 >nul
title FlashLink 雙向檔案傳輸服務 (Port 47995)
cd /d "%~dp0"
python flashlink_file_server.py
pause
