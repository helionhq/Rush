# Run a comprehensive gameplay feel, physics, audio, and 3D review with Claude Opus 5.5 on high.
# Usage: .\tools\run_opus_review.ps1

$prompt = @"
Review the entire Rush iOS endless highway driving game in this workspace:
1. Driving feel, acceleration curves, gear shifts, steering responsiveness, clean-cut surge, and camera juice (Rush/Models/CarSpec.swift, Rush/Engine/DrivingPhysics.swift, Rush/Engine/HighwaySceneController.swift).
2. Traffic pacing across Light, Rush (Default), and Heavy modes, anti-wall solvability, telegraphed lane changes, and near-miss / thread-the-needle detection (Rush/Engine/TrafficDirector.swift).
3. Real-time procedural engine synthesis, gear-shift bangs, overrun crackles, supercharger/turbo notes, and stereo Doppler whooshes (Rush/Engine/EngineAudioEngine.swift).
4. 3D vehicle models (tools/models_gen/car_raptor.py, car_hypercar.py, car_megacar.py, traffic_cars.py) and SceneKit PBR + wheel pivot integration (Rush/Engine/ModelLoader.swift).
5. SwiftUI HUD, multi-touch controls, and iOS 16+ XcodeGen/GitHub Actions build setup (Rush/Views/*, project.yml, .github/workflows/build-ipa.yml).

Give concrete, prioritized, actionable feedback with file paths and line numbers. Do NOT edit files unless asked.
"@

if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
    Write-Error "Claude Code CLI ('claude') was not found on PATH. Install Claude Code and retry."
    exit 1
}

$prompt | claude -p --model opus --effort high --output-format text
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
