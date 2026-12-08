@echo off
title R.E.C.O.N.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Recon.ps1" %*
if not "%~1"=="" pause
