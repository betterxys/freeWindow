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

    // 2. 1:1 mapping from real FreeWindowNext runtime signals to Snoopy sprite state, FPS & FX
    let focusedDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused))
    let flowDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isInFlowGrace: true))
    let scatteredDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: true))
    let restoredDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isRestoredCelebrating: true))
    let afterRestoredDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasSceneNudge: false, isRestoredCelebrating: false))
    let postureDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .postureAlert))
    let warningDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .warning15s))
    let breakingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .breaking))
    let awayDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .awayPaused))

    check("Core states map 1:1 to Snoopy sprites, tuned FPS, and FX flags (focused/flow/scattered/restored/posture/warning/breaking)",
          focusedDecision.spriteState == .focused && focusedDecision.framesPerSecond == 6.0 && focusedDecision.shouldRunAnimationTimer
          && flowDecision.spriteState == .flow && flowDecision.framesPerSecond == 4.5
          && scatteredDecision.spriteState == .scattered && scatteredDecision.framesPerSecond == 8.0 && scatteredDecision.showScatteredMiniWindows
          && restoredDecision.spriteState == .restored && restoredDecision.framesPerSecond == 9.0 && restoredDecision.showConvergedMiniWindows && restoredDecision.showRestoredNotes
          && afterRestoredDecision.spriteState == .focused && !afterRestoredDecision.showRestoredNotes
          && postureDecision.spriteState == .posture && postureDecision.framesPerSecond == 2.5 && SnoopyPetStateResolver.postureDemoDurationSeconds == 6.0
          && warningDecision.spriteState == .warning && warningDecision.framesPerSecond == 6.0
          && breakingDecision.spriteState == .breaking && breakingDecision.framesPerSecond == 3.5 && breakingDecision.showSleepZzz
          && awayDecision.spriteState == .breaking && awayDecision.showSleepZzz)

    // 3. Remaining real states map cleanly without ever falling back to legacy clock capsule
    let awaitingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isInFlowGrace: true, isAwaitingIntention: true))
    let driftingDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isIntentionDrifting: true))
    let commsDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .commsMode))
    let bufferDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .postBreakBuffer))
    let handoffDecision = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, hasResumeHandoff: true))
    check("Secondary states (awaitingIntention/drifting/commsMode/postBreakBuffer/resumeHandoff) map cleanly to Snoopy actions",
          awaitingDecision.spriteState == .focused && !awaitingDecision.isSubtleDriftHint
          && driftingDecision.spriteState == .focused && driftingDecision.isSubtleDriftHint
          && commsDecision.spriteState == .flow
          && bufferDecision.spriteState == .flow
          && handoffDecision.spriteState == .focused)

    // 4. Interaction priority: drag > pet > restored celebration > warning > posture > scattered > base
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
    check("Interaction priority enforces drag > pet (with heart FX) > restored celebration (2.5s) > background states",
          dragOverridesAll.spriteState == .drag && !dragOverridesAll.showPetHeart
          && petOverridesBase.spriteState == .pet && petOverridesBase.showPetHeart
          && restoredOverridesScattered.spriteState == .restored && restoredOverridesScattered.showRestoredNotes
          && abs(SnoopyPetStateResolver.restoredCelebrationDurationSeconds - 2.5) < 0.001)

    // 5. Low-CPU animation timer shutdown guards (meeting/hidden/lock/sleep)
    let hiddenMeeting = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .meetingPaused, isHiddenOrMeeting: true))
    let lockedScreen = SnoopyPetStateResolver.resolve(SnoopyPetSignalSnapshot(mood: .focused, isScreenLockedOrAsleep: true))
    check("Animation timer stops completely when hidden, in meeting, or screen locked/asleep",
          !hiddenMeeting.shouldRunAnimationTimer
          && !lockedScreen.shouldRunAnimationTimer)

    // 6. Strict fixed-dimension panel geometry (animation frames never resize NSWindow)
    let compactSize = SnoopyPetPanelLayout.panelSize(hasBubble: false, hasSnooze: false, hasHandoff: false, hasSceneNudge: false)
    let nudgeSize = SnoopyPetPanelLayout.panelSize(hasBubble: false, hasSnooze: false, hasHandoff: false, hasSceneNudge: true)
    let tallSize = SnoopyPetPanelLayout.panelSize(hasBubble: true, hasSnooze: true, hasHandoff: false, hasSceneNudge: false)
    let stageRectCompact = SnoopyPetPanelLayout.petStageLocalRect(
        panelWidth: CGFloat(compactSize.width),
        panelHeight: CGFloat(compactSize.height)
    )
    check("Snoopy panel layout uses strict fixed compact/expanded sizes and non-overlapping upper card threshold",
          compactSize.width == SnoopyPetPanelLayout.compactPanelWidth
          && compactSize.height == SnoopyPetPanelLayout.compactPanelHeight
          && nudgeSize.width == SnoopyPetPanelLayout.expandedPanelWidth
          && tallSize.height == SnoopyPetPanelLayout.expandedTallHeight
          && stageRectCompact.minX >= 0 && stageRectCompact.maxX <= CGFloat(compactSize.width)
          && SnoopyPetPanelLayout.upperCardMinY >= stageRectCompact.maxY)

    // 7. Coexistence of single-tap petting, zero-delay double-click task board toggle, drag threshold, and upper card clicks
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
