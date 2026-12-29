import AppKit
import Foundation
import FreeWindowNextCore

func runSnoopyPetTests() {
    print("--- Snoopy Sprite Pet Asset, State Mapping, Power Guard & Gesture Tests ---")

    // 1. Full 35-asset Retina PNG bundle loading verification (zero hardcoded absolute paths)
    let cache = SnoopySpriteCache.shared
    check("SnoopySpriteCache resolves bundle root and loads all 35 PNG assets (34 frames + heart FX)",
          cache.rootURL != nil
          && cache.isComplete
          && cache.loadedSpriteFrameCount == 34
          && cache.loadedTotalAssetCount == 35
          && cache.missingRelativePaths.isEmpty
          && cache.telemetrySummary == "35/35")

    var allFramePixelsValid = true
    for state in SnoopySpriteState.allCases {
        let frames = cache.framesByState[state] ?? []
        if frames.count != state.expectedFrameCount {
            allFramePixelsValid = false
            break
        }
        for img in frames {
            guard let rep = img.representations.first as? NSBitmapImageRep,
                  rep.pixelsWide == 256, rep.pixelsHigh == 256 else {
                allFramePixelsValid = false
                break
            }
        }
    }
    let heartRep = cache.heartImage?.representations.first as? NSBitmapImageRep
    check("All 9 Snoopy states have exact 256x256 Retina PNG frames and fx/heart.png is 128x128 with safe wrap indexing",
          allFramePixelsValid
          && heartRep?.pixelsWide == 128
          && heartRep?.pixelsHigh == 128
          && cache.frame(for: .focused, index: 0) != nil
          && cache.frame(for: .focused, index: 99) != nil
          && cache.frame(for: .pet, index: -1) != nil)

    // 2. Calm deep-work stillness policy: steady focus / flow / comms / post-break buffer / away stay completely still on frame_0 with timer stopped
    let focusedDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused))
    let flowDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isInFlowGrace: true))
    let commsDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .commsMode))
    let bufferDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .postBreakBuffer))
    let awayDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .awayPaused))

    check("Deep-work steady states (focused/flow/commsMode/postBreakBuffer/awayPaused) lock to static frame_0 with shouldAnimate == false and timer stopped",
          focusedDecision.spriteState == .focused && !focusedDecision.shouldAnimate && !focusedDecision.shouldRunAnimationTimer && focusedDecision.staticFrameIndex == 0 && focusedDecision.animationInterval == nil
          && flowDecision.spriteState == .flow && !flowDecision.shouldAnimate && !flowDecision.shouldRunAnimationTimer && flowDecision.staticFrameIndex == 0 && flowDecision.animationInterval == nil
          && commsDecision.spriteState == .flow && !commsDecision.shouldAnimate && !commsDecision.shouldRunAnimationTimer
          && bufferDecision.spriteState == .flow && !bufferDecision.shouldAnimate && !bufferDecision.shouldRunAnimationTimer
          && awayDecision.spriteState == .breaking && !awayDecision.shouldAnimate && !awayDecision.shouldRunAnimationTimer && !awayDecision.showSleepZzz)

    // 3. Reminder and active-break states animate at tuned FPS with bounded attention bursts and settle back to static frame_0
    let scatteredBurstDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: true, isSceneNudgeAnimating: true))
    let scatteredSettledDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: true, isSceneNudgeAnimating: false))
    let restoredDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isRestoredCelebrating: true))
    let afterRestoredDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: false, isRestoredCelebrating: false))
    let postureDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .postureAlert))
    let afterPostureDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused))
    let warningDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .warning15s))
    let breakingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .breaking))

    check("Reminder and active-break states (scattered 4s burst -> settled still, restored 2.5s, posture 6s, warning, breaking) animate as bounded cues and settle back to static frame_0",
          scatteredBurstDecision.spriteState == .scattered && scatteredBurstDecision.shouldAnimate && scatteredBurstDecision.shouldRunAnimationTimer && scatteredBurstDecision.framesPerSecond == 8.0 && scatteredBurstDecision.showScatteredMiniWindows
          && abs(SnoopyPetStateResolver.sceneNudgeAttentionDurationSeconds - 4.0) < 0.001
          && scatteredSettledDecision.spriteState == .scattered && !scatteredSettledDecision.shouldAnimate && !scatteredSettledDecision.shouldRunAnimationTimer && scatteredSettledDecision.staticFrameIndex == 0 && scatteredSettledDecision.showScatteredMiniWindows
          && restoredDecision.spriteState == .restored && restoredDecision.shouldAnimate && restoredDecision.shouldRunAnimationTimer && restoredDecision.framesPerSecond == 9.0 && restoredDecision.showConvergedMiniWindows && restoredDecision.showRestoredNotes
          && afterRestoredDecision.spriteState == .focused && !afterRestoredDecision.shouldAnimate && !afterRestoredDecision.shouldRunAnimationTimer && afterRestoredDecision.staticFrameIndex == 0 && !afterRestoredDecision.showRestoredNotes
          && postureDecision.spriteState == .posture && postureDecision.shouldAnimate && postureDecision.shouldRunAnimationTimer && postureDecision.framesPerSecond == 2.5 && SnoopyPetStateResolver.postureDemoDurationSeconds == 6.0
          && afterPostureDecision.spriteState == .focused && !afterPostureDecision.shouldAnimate && !afterPostureDecision.shouldRunAnimationTimer
          && warningDecision.spriteState == .warning && warningDecision.shouldAnimate && warningDecision.shouldRunAnimationTimer && warningDecision.framesPerSecond == 6.0
          && breakingDecision.spriteState == .breaking && breakingDecision.shouldAnimate && breakingDecision.shouldRunAnimationTimer && breakingDecision.framesPerSecond == 2.5 && breakingDecision.showSleepZzz)

    // 4. Regression (2026-12-29 15:57 incident): subtle focus cues (drifting / awaiting intention / resume handoff)
    // MUST stay completely still on frame_0 with timer stopped; drift uses steady gold badge stroke, never continuous swaying.
    let awaitingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isInFlowGrace: true, isAwaitingIntention: true))
    let driftingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isIntentionDrifting: true))
    let driftPalette = SnoopyWatchDialTheme.resolve(mood: .focused, isInFlowGrace: false, spriteState: driftingDecision.spriteState, isSubtleDriftHint: driftingDecision.isSubtleDriftHint)
    let handoffDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasResumeHandoff: true))
    check("Subtle focus cues (awaitingIntention/drifting/resumeHandoff) never cause continuous swaying—locked to static frame_0 with timer stopped and steady gold border on drift",
          awaitingDecision.spriteState == .focused && !awaitingDecision.shouldAnimate && !awaitingDecision.shouldRunAnimationTimer && awaitingDecision.staticFrameIndex == 0 && !awaitingDecision.isSubtleDriftHint
          && driftingDecision.spriteState == .focused && !driftingDecision.shouldAnimate && !driftingDecision.shouldRunAnimationTimer && driftingDecision.staticFrameIndex == 0 && driftingDecision.isSubtleDriftHint
          && driftPalette.tone == .driftGold && driftPalette.badgeStrokeColor == SnoopyWatchDialTheme.driftGold
          && handoffDecision.spriteState == .focused && !handoffDecision.shouldAnimate && !handoffDecision.shouldRunAnimationTimer && handoffDecision.staticFrameIndex == 0)

    // 5. Direct user interaction priority: drag > pet > restored celebration > warning > posture > scattered > base (and returns to still focus)
    let dragOverridesAll = SnoopyPetStateResolver.resolve(
        SnoopyPetSignalSnapshot(
            mood: .warning15s,
            hasSceneNudge: true,
            isDragging: true,
            isPettingActive: true,
            isRestoredCelebrating: true
        )
    )
    let petOverridesBase = SnoopyPetStateResolver.resolve(
        SnoopyPetSignalSnapshot(
            mood: .focused,
            hasSceneNudge: true,
            isPettingActive: true
        )
    )
    let restoredOverridesScattered = SnoopyPetStateResolver.resolve(
        SnoopyPetSignalSnapshot(
            mood: .focused,
            hasSceneNudge: true,
            isRestoredCelebrating: true
        )
    )
    check("Interaction priority enforces drag > pet (with heart FX) > restored celebration (2.5s) and all actively animate",
          dragOverridesAll.spriteState == .drag && dragOverridesAll.shouldAnimate && dragOverridesAll.shouldRunAnimationTimer && !dragOverridesAll.showPetHeart
          && petOverridesBase.spriteState == .pet && petOverridesBase.shouldAnimate && petOverridesBase.shouldRunAnimationTimer && petOverridesBase.showPetHeart
          && restoredOverridesScattered.spriteState == .restored && restoredOverridesScattered.shouldAnimate && restoredOverridesScattered.shouldRunAnimationTimer && restoredOverridesScattered.showRestoredNotes
          && abs(SnoopyPetStateResolver.restoredCelebrationDurationSeconds - 2.5) < 0.001)

    // 6. Low-CPU animation timer shutdown guards (meeting/hidden/lock/sleep even during otherwise animated states)
    let hiddenMeeting = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .meetingPaused, isHiddenOrMeeting: true))
    let hiddenScattered = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: true, isHiddenOrMeeting: true))
    let lockedWarning = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .warning15s, isScreenLockedOrAsleep: true))
    check("Animation timer stops completely when hidden, in meeting, or screen locked/asleep even for active reminder states",
          !hiddenMeeting.shouldAnimate && !hiddenMeeting.shouldRunAnimationTimer
          && hiddenScattered.shouldAnimate && !hiddenScattered.shouldRunAnimationTimer
          && lockedWarning.shouldAnimate && !lockedWarning.shouldRunAnimationTimer)

    // 7. Scheme-A comic watch dial pie-sector geometry & 12-hour tick marks
    let ticks = SnoopyWatchDialGeometry.twelveHourTicks(
        centerX: Double(SnoopyPetPanelLayout.watchDialDiameter / 2.0),
        centerY: Double(SnoopyPetPanelLayout.watchDialDiameter / 2.0),
        ringRadius: Double(SnoopyPetPanelLayout.watchTickRingRadius)
    )
    let majorTickIndices = ticks.filter(\.isMajor).map(\.index)
    let dialRadius = Double(SnoopyPetPanelLayout.watchDialDiameter / 2.0)
    let pieRadius = Double(SnoopyPetPanelLayout.watchPieDiameter / 2.0)
    check("Watch dial pie-sector geometry clamps safely, sweeps clockwise from 12 o'clock, and places 12 ticks cleanly in the cream bezel",
          SnoopyWatchDialGeometry.clampedFraction(1.25) == 1.0
          && SnoopyWatchDialGeometry.clampedFraction(-0.2) == 0.0
          && SnoopyWatchDialGeometry.clampedFraction(.nan) == 0.0
          && abs(SnoopyWatchDialGeometry.sectorSweepDegrees(remainingFraction: 0.85) - 306.0) < 0.001
          && abs(SnoopyWatchDialGeometry.sectorSweepDegrees(remainingFraction: 0.25) - 90.0) < 0.001
          && abs(SnoopyWatchDialGeometry.sectorEndAngleDegrees(remainingFraction: 0.25) - 0.0) < 0.001
          && SnoopyWatchDialGeometry.isFullCircle(remainingFraction: 1.0)
          && !SnoopyWatchDialGeometry.isFullCircle(remainingFraction: 0.85)
          && SnoopyWatchDialGeometry.hasVisibleSector(remainingFraction: 0.03)
          && !SnoopyWatchDialGeometry.hasVisibleSector(remainingFraction: 0.0)
          && ticks.count == 12
          && majorTickIndices == [0, 3, 6, 9]
          && Double(SnoopyPetPanelLayout.watchTickRingRadius) > pieRadius
          && Double(SnoopyPetPanelLayout.watchTickRingRadius) < dialRadius)

    // 8. Scheme-A comic watch dial status color semantics
    let focusPalette = SnoopyWatchDialTheme.resolve(mood: .focused, isInFlowGrace: false, spriteState: .focused, isSubtleDriftHint: false)
    let warningPalette = SnoopyWatchDialTheme.resolve(mood: .warning15s, isInFlowGrace: false, spriteState: .warning, isSubtleDriftHint: false)
    let flowPalette = SnoopyWatchDialTheme.resolve(mood: .focused, isInFlowGrace: true, spriteState: .flow, isSubtleDriftHint: false)
    let breakingPalette = SnoopyWatchDialTheme.resolve(mood: .breaking, isInFlowGrace: false, spriteState: .breaking, isSubtleDriftHint: false)
    let posturePalette = SnoopyWatchDialTheme.resolve(mood: .postureAlert, isInFlowGrace: false, spriteState: .posture, isSubtleDriftHint: false)
    let bufferPalette = SnoopyWatchDialTheme.resolve(mood: .postBreakBuffer, isInFlowGrace: false, spriteState: .flow, isSubtleDriftHint: false)
    let awayPalette = SnoopyWatchDialTheme.resolve(mood: .awayPaused, isInFlowGrace: false, spriteState: .breaking, isSubtleDriftHint: false)
    let petDuringFocus = SnoopyWatchDialTheme.resolve(mood: .focused, isInFlowGrace: false, spriteState: .pet, isSubtleDriftHint: false)
    check("Watch dial palette distinguishes focus (emerald), warning (amber), flow & breaking (sky blue), posture (coral), neutral buffer/paused, and keeps sector steady during pet",
          focusPalette.tone == .focusEmerald && focusPalette.sectorColor == SnoopyWatchDialTheme.emerald && focusPalette.badgeStrokeColor == SnoopyWatchDialTheme.emerald
          && warningPalette.tone == .warningAmber && warningPalette.sectorColor == SnoopyWatchDialTheme.amber && warningPalette.badgeStrokeColor == SnoopyWatchDialTheme.amber
          && flowPalette.tone == .flowSkyBlue && flowPalette.sectorColor == SnoopyWatchDialTheme.skyBlue
          && breakingPalette.tone == .flowSkyBlue && breakingPalette.sectorColor == SnoopyWatchDialTheme.skyBlue
          && posturePalette.tone == .postureCoral && posturePalette.sectorColor == SnoopyWatchDialTheme.coral
          && bufferPalette.tone == .neutralBuffer && awayPalette.tone == .pausedSlate
          && petDuringFocus.tone == .petRose && petDuringFocus.sectorColor == SnoopyWatchDialTheme.emerald && petDuringFocus.badgeStrokeColor == SnoopyWatchDialTheme.petRose)

    // 9. Strict fixed-dimension panel geometry (watch dial + 6-o'clock badge + FX margins never clip or resize NSWindow on frames)
    let compactSize = SnoopyPetPanelLayout.panelSize(hasBubble: false, hasSnooze: false, hasHandoff: false, hasSceneNudge: false)
    let nudgeSize = SnoopyPetPanelLayout.panelSize(hasBubble: false, hasSnooze: false, hasHandoff: false, hasSceneNudge: true)
    let tallSize = SnoopyPetPanelLayout.panelSize(hasBubble: true, hasSnooze: true, hasHandoff: false, hasSceneNudge: false)
    let stageRectCompact = SnoopyPetPanelLayout.petStageLocalRect(
        panelWidth: CGFloat(compactSize.width),
        panelHeight: CGFloat(compactSize.height)
    )
    let dialTopY = SnoopyPetPanelLayout.watchDialCenterY - SnoopyPetPanelLayout.watchDialDiameter / 2.0
    let badgeBottomY = SnoopyPetPanelLayout.timerBadgeCenterY + SnoopyPetPanelLayout.timerBadgeHeight / 2.0
    check("Snoopy watch dial panel layout uses strict fixed compact/expanded sizes with non-clipping margins and non-overlapping upper card threshold",
          compactSize.width == SnoopyPetPanelLayout.compactPanelWidth
          && compactSize.height == SnoopyPetPanelLayout.compactPanelHeight
          && nudgeSize.width == SnoopyPetPanelLayout.expandedPanelWidth
          && tallSize.height == SnoopyPetPanelLayout.expandedTallHeight
          && dialTopY >= 10
          && badgeBottomY <= SnoopyPetPanelLayout.stageHeight
          && stageRectCompact.minX >= 0 && stageRectCompact.maxX <= CGFloat(compactSize.width)
          && SnoopyPetPanelLayout.upperCardMinY >= stageRectCompact.maxY)

    // 10. Coexistence of single-tap petting, zero-delay double-click task board toggle, drag threshold, and upper card clicks
    let classifier = PetHUDClickGestureClassifier()
    // Single tap (delta < 2pt) -> triggers tap (pet) and immediately allows subsequent clickCount==2 double-click
    let firstClick = classifier.classifyMouseDown(
        isPrimaryLeftButton: true,
        isControlModified: false,
        clickCount: 1,
        isUpperInteractiveCardHit: false,
        screenX: 500,
        screenY: 300
    )
    let wasSingleTap = classifier.completeDrag(deltaX: 0.5, deltaY: 0.5)
    let secondClick = classifier.classifyMouseDown(
        isPrimaryLeftButton: true,
        isControlModified: false,
        clickCount: 2,
        isUpperInteractiveCardHit: false,
        screenX: 502,
        screenY: 301
    )
    // Real drag (delta >= 2pt) -> neither triggers single-tap pet nor allows accidental double-click toggle
    let dragClick = classifier.classifyMouseDown(
        isPrimaryLeftButton: true,
        isControlModified: false,
        clickCount: 1,
        isUpperInteractiveCardHit: false,
        screenX: 500,
        screenY: 300
    )
    let dragTapResult = classifier.completeDrag(deltaX: 12.0, deltaY: 6.0)
    let postDragSecondClick = classifier.classifyMouseDown(
        isPrimaryLeftButton: true,
        isControlModified: false,
        clickCount: 2,
        isUpperInteractiveCardHit: false,
        screenX: 512,
        screenY: 306
    )
    // Upper interactive button click ("归位" / "推迟 15 分") passes directly to SwiftUI
    let upperBtnClick = classifier.classifyMouseDown(
        isPrimaryLeftButton: true,
        isControlModified: false,
        clickCount: 1,
        isUpperInteractiveCardHit: true,
        screenX: 500,
        screenY: 460
    )
    check("Single-tap petting, zero-delay double-click task board toggle, drag threshold (>=2pt), and upper button clicks coexist cleanly",
          firstClick == .startDrag
          && wasSingleTap
          && secondClick == .doubleClickToggleTaskBoard
          && dragClick == .startDrag
          && !dragTapResult
          && postDragSecondClick == .startDrag
          && upperBtnClick == .passToUpperCard)
}
