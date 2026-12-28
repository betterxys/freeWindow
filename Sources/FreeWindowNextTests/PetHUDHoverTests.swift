import Foundation
import FreeWindowNextCore

func runPetHUDHoverTests() {
    print("--- PetHUD Adaptive Width & Hover Detail Popover Tests ---")

    // 1. Short task tags remain compact (212pt capsule / 228pt panel)
    let shortMetrics = PetHUDAdaptiveLayout.panelMetrics(
        statusLabel: "专注中",
        taskTag: "常规专注"
    )
    check("PetHUD short tag keeps compact 212pt capsule and 228pt panel without truncation",
          shortMetrics.capsuleWidth == PetHUDAdaptiveLayout.minCapsuleWidth
          && shortMetrics.panelWidth == 228
          && shortMetrics.panelHeight == 98
          && !shortMetrics.isLikelyTruncated)

    // 2. Typical 8-12 char Chinese & mixed tags expand smoothly without truncation
    let mixedTagMetrics = PetHUDAdaptiveLayout.panelMetrics(
        statusLabel: "专注中",
        taskTag: "Agent 高打分评测集"
    )
    let twelveCharChineseTag = "智能体记忆架构与高打分优化" // 13 chars -> test exact 12-char too
    let exact12Chinese = String(twelveCharChineseTag.prefix(12))
    let chinese12Metrics = PetHUDAdaptiveLayout.panelMetrics(
        statusLabel: "专注中",
        taskTag: exact12Chinese
    )
    check("PetHUD mixed 8-10 char tag expands cleanly beyond 212pt without truncation",
          mixedTagMetrics.capsuleWidth > PetHUDAdaptiveLayout.minCapsuleWidth
          && mixedTagMetrics.capsuleWidth <= PetHUDAdaptiveLayout.maxCapsuleWidth
          && mixedTagMetrics.panelWidth == mixedTagMetrics.capsuleWidth + PetHUDAdaptiveLayout.horizontalPanelPadding
          && !mixedTagMetrics.isLikelyTruncated)
    check("PetHUD 12-char Chinese tag fits cleanly within max capsule width without truncation",
          exact12Chinese.count == 12
          && chinese12Metrics.capsuleWidth > mixedTagMetrics.capsuleWidth
          && chinese12Metrics.capsuleWidth <= PetHUDAdaptiveLayout.maxCapsuleWidth
          && chinese12Metrics.panelWidth < 320
          && !chinese12Metrics.isLikelyTruncated)

    // Expanded upper cards (bubble / handoff / scene nudge) stay aligned & never clip a wide capsule
    let wideWithHandoff = PetHUDAdaptiveLayout.panelMetrics(
        statusLabel: "专注中",
        taskTag: exact12Chinese,
        hasBubble: false,
        hasSnooze: false,
        hasHandoff: true,
        hasSceneNudge: false
    )
    check("PetHUD expanded handoff card widens panel to accommodate wide capsule with zero clipping",
          wideWithHandoff.panelWidth >= wideWithHandoff.capsuleWidth + PetHUDAdaptiveLayout.horizontalPanelPadding
          && wideWithHandoff.panelWidth >= 268
          && wideWithHandoff.panelHeight >= 216)

    // 3. Extra-long tag caps safely at maxCapsuleWidth while hover content stays 100% untruncated & wraps
    let superLongTag = "跨项目多智能体高打分评测数据集清洗与端到端回归基线核验任务"
    let longMetrics = PetHUDAdaptiveLayout.panelMetrics(
        statusLabel: "专注中",
        taskTag: superLongTag
    )
    check("PetHUD super-long tag clamps capsule at maxCapsuleWidth (296pt) and flags likely truncation",
          longMetrics.capsuleWidth == PetHUDAdaptiveLayout.maxCapsuleWidth
          && longMetrics.panelWidth == PetHUDAdaptiveLayout.maxCapsuleWidth + PetHUDAdaptiveLayout.horizontalPanelPadding
          && longMetrics.isLikelyTruncated)

    let shortHover = PetHUDHoverLayout.buildContent(
        from: PetHUDHoverInput(
            statusLabel: "专注中",
            countdownText: "30:32",
            taskTag: "常规专注",
            todayFullFocusCycles: 1
        )
    )
    let longHover = PetHUDHoverLayout.buildContent(
        from: PetHUDHoverInput(
            statusLabel: "专注中",
            countdownText: "30:32",
            taskTag: superLongTag,
            todayFullFocusCycles: 3
        )
    )
    let shortHoverSize = PetHUDHoverLayout.estimatedPopoverSize(for: shortHover)
    let longHoverSize = PetHUDHoverLayout.estimatedPopoverSize(for: longHover)
    check("PetHUD hover content preserves untruncated super-long tag and expands height for multiline wrapping",
          shortHover.statusTimeLine == "专注中 · 剩余 30:32"
          && shortHover.cyclesLine == "今日已完成 1 轮"
          && !shortHover.hasMetadata
          && longHover.fullTaskTag == superLongTag
          && longHover.cyclesLine == "今日已完成 3 轮"
          && longHoverSize.w == PetHUDHoverLayout.maxPopoverWidth
          && longHoverSize.h > shortHoverSize.h)

    // Elapsed time mode & negative cycles safety
    let elapsedHover = PetHUDHoverLayout.buildContent(
        from: PetHUDHoverInput(
            statusLabel: "心流宽限",
            countdownText: "04:18",
            isElapsedTime: true,
            taskTag: "  ",
            todayFullFocusCycles: -2
        )
    )
    check("PetHUD hover supports elapsed time label, blank tag fallback, and non-negative cycles",
          elapsedHover.statusTimeLine == "心流宽限 · 累计 04:18"
          && elapsedHover.fullTaskTag == "常规专注"
          && elapsedHover.cyclesLine == "今日已完成 0 轮")

    // 4. Memory Hub authoritative task metadata formatting & resolver matching
    let hubCandidate = MemoryHubTaskCandidate(
        id: "t-agent-eval",
        title: "Agent 高打分评测集与回归口径落地",
        project: "评测体系",
        projectKey: "eval-pipeline",
        status: "OPEN",
        nextStep: "补齐高打分负样本并核对基线召回率",
        aliases: ["agent-eval", "高打分评测"],
        updatedAt: "2026-12-28T10:30:00+08:00",
        personalFocus: "priority"
    )
    let resolvedMeta = PetHUDTaskMetadataResolver.resolve(
        taskTag: hubCandidate.compactDisplayTag(),
        candidates: [hubCandidate],
        preferredCandidate: nil
    )
    let unrelatedMeta = PetHUDTaskMetadataResolver.resolve(
        taskTag: "临时整理桌面文件",
        candidates: [hubCandidate],
        preferredCandidate: hubCandidate
    )
    check("PetHUDTaskMetadataResolver matches active Memory Hub task and clears stale metadata for unrelated tag",
          resolvedMeta?.projectName == "评测体系"
          && resolvedMeta?.nextStep == "补齐高打分负样本并核对基线召回率"
          && unrelatedMeta == nil)

    let metaHover = PetHUDHoverLayout.buildContent(
        from: PetHUDHoverInput(
            statusLabel: "专注中",
            countdownText: "28:15",
            taskTag: hubCandidate.compactDisplayTag(),
            todayFullFocusCycles: 2,
            taskMetadata: resolvedMeta
        )
    )
    let metaHoverSize = PetHUDHoverLayout.estimatedPopoverSize(for: metaHover)
    check("PetHUD hover content includes Memory Hub project, next_step, and full canonical title when tag is shorter",
          metaHover.hasMetadata
          && metaHover.projectLine == "项目：评测体系"
          && metaHover.nextStepLine == "下一步：补齐高打分负样本并核对基线召回率"
          && metaHover.canonicalTitle == "Agent 高打分评测集与回归口径落地"
          && metaHover.plainTextSummary.contains("项目：评测体系")
          && metaHover.plainTextSummary.contains("下一步：补齐高打分负样本并核对基线召回率")
          && metaHoverSize.h > shortHoverSize.h)

    // Deduplicate canonicalTitle when fullTaskTag already equals canonical task title
    let exactTitleHover = PetHUDHoverLayout.buildContent(
        from: PetHUDHoverInput(
            statusLabel: "专注中",
            countdownText: "25:00",
            taskTag: hubCandidate.title,
            todayFullFocusCycles: 1,
            taskMetadata: resolvedMeta
        )
    )
    check("PetHUD hover deduplicates canonicalTitle when fullTaskTag already matches task title",
          exactTitleHover.canonicalTitle == nil
          && exactTitleHover.projectLine == "项目：评测体系"
          && exactTitleHover.nextStepLine == "下一步：补齐高打分负样本并核对基线召回率")

    // 5. Screen boundary clamping (top, bottom, left, right, multi-display including negative coords)
    let mainScreen = WMRect(x: 0, y: 25, w: 1512, h: 957) // maxX=1512, maxY=982
    let right4KScreen = WMRect(x: 1512, y: 0, w: 2560, h: 1440) // maxX=4072, maxY=1440
    let leftNegScreen = WMRect(x: -1920, y: -120, w: 1920, h: 1080) // maxX=0, maxY=960
    let allScreens = [leftNegScreen, mainScreen, right4KScreen]
    let popSize = (w: 300, h: 140)

    // 5a. Pet near bottom edge -> places ABOVE cleanly inside mainScreen
    let bottomAnchor = WMRect(x: 1200, y: 40, w: 260, h: 88)
    let abovePlacement = PetHUDHoverLayout.computePlacement(
        anchorRect: bottomAnchor,
        popoverSize: popSize,
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    check("PetHUD hover near bottom edge prefers above and stays inside screen bounds",
          abovePlacement.edge == .above
          && abovePlacement.frame.y >= bottomAnchor.maxY
          && abovePlacement.frame.maxY <= mainScreen.maxY - PetHUDHoverLayout.defaultScreenMargin
          && abovePlacement.frame.x >= mainScreen.x + PetHUDHoverLayout.defaultScreenMargin
          && abovePlacement.frame.maxX <= mainScreen.maxX - PetHUDHoverLayout.defaultScreenMargin)

    // 5b. Pet near top edge -> flips BELOW so it never overflows top bar
    let topAnchor = WMRect(x: 700, y: 880, w: 260, h: 88) // maxY = 968, only 14pt below top
    let belowPlacement = PetHUDHoverLayout.computePlacement(
        anchorRect: topAnchor,
        popoverSize: popSize,
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    check("PetHUD hover near top edge flips below and stays strictly inside visible bounds",
          belowPlacement.edge == .below
          && belowPlacement.frame.maxY <= topAnchor.y
          && belowPlacement.frame.y >= mainScreen.y + PetHUDHoverLayout.defaultScreenMargin
          && belowPlacement.frame.maxY <= mainScreen.maxY - PetHUDHoverLayout.defaultScreenMargin)

    // 5c. Pet flush against left edge on negative-coord secondary display -> clamps X inside left display
    let leftEdgeAnchor = WMRect(x: -1918, y: 300, w: 220, h: 88)
    let leftPlacement = PetHUDHoverLayout.computePlacement(
        anchorRect: leftEdgeAnchor,
        popoverSize: popSize,
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    check("PetHUD hover at left edge of negative-coord display clamps cleanly without horizontal overflow",
          leftPlacement.frame.x >= leftNegScreen.x + PetHUDHoverLayout.defaultScreenMargin
          && leftPlacement.frame.maxX <= leftNegScreen.maxX - PetHUDHoverLayout.defaultScreenMargin
          && leftPlacement.frame.y >= leftNegScreen.y + PetHUDHoverLayout.defaultScreenMargin
          && leftPlacement.frame.maxY <= leftNegScreen.maxY - PetHUDHoverLayout.defaultScreenMargin)

    // 5d. Pet flush against right edge on 4K display -> clamps X inside right display
    let rightEdgeAnchor = WMRect(x: 3840, y: 120, w: 228, h: 88)
    let rightPlacement = PetHUDHoverLayout.computePlacement(
        anchorRect: rightEdgeAnchor,
        popoverSize: popSize,
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    check("PetHUD hover at right edge of external 4K display clamps cleanly without right overflow",
          rightPlacement.frame.maxX <= right4KScreen.maxX - PetHUDHoverLayout.defaultScreenMargin
          && rightPlacement.frame.x >= right4KScreen.x + PetHUDHoverLayout.defaultScreenMargin)

    // 5e. Adaptive panel resize preserves right edge anchor on right side & clamps safely on left edge
    let oldRightFrame = WMRect(x: 1260, y: 80, w: 228, h: 98) // maxX = 1488
    let widenedRightOrigin = PetHUDAdaptiveLayout.resizedPanelOrigin(
        oldFrame: oldRightFrame,
        newSize: (w: 300, h: 98),
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    let oldLeftFrame = WMRect(x: 4, y: 80, w: 228, h: 98) // near left edge
    let widenedLeftOrigin = PetHUDAdaptiveLayout.resizedPanelOrigin(
        oldFrame: oldLeftFrame,
        newSize: (w: 300, h: 98),
        visibleFrames: allScreens,
        primaryFrame: mainScreen
    )
    check("PetHUD adaptive resize preserves right anchor and clamps left edge without off-screen overflow",
          widenedRightOrigin.x + 300 == oldRightFrame.maxX
          && widenedRightOrigin.y == oldRightFrame.y
          && widenedLeftOrigin.x >= mainScreen.x
          && widenedLeftOrigin.x + 300 <= mainScreen.maxX)
}
