import Foundation

extension CostUsageScanner {
    static func codexLogicalTargetHasUnconsumedTail(
        metadata: CodexFileMetadata,
        cached: CostUsageFileUsage) -> Bool
    {
        let parsedBytes = cached.parsedBytes ?? cached.size
        let targetSize = cached.codexScanTargetSize ?? cached.size
        return parsedBytes < metadata.size || targetSize < metadata.size
    }

    static func codexResumableScanTargetSize(
        metadata: CodexFileMetadata,
        cached: CostUsageFileUsage) -> Int64?
    {
        let startOffset = cached.parsedBytes ?? cached.size
        let targetSize = cached.codexScanTargetSize ?? cached.size
        let hasMatchingResumeOffset = cached.codexJSONLResumeState?.offset == nil
            || cached.codexJSONLResumeState?.offset == startOffset
        guard cached.codexScanComplete == false,
              cached.codexScanFileId != nil,
              cached.codexScanFileId == metadata.fileId,
              startOffset > 0,
              startOffset <= targetSize,
              targetSize <= metadata.size,
              startOffset < targetSize || cached.codexJSONLResumeState != nil,
              cached.codexTokenIndexAnchor?.indexedBytes == startOffset,
              hasMatchingResumeOffset,
              cached.codexTokenIndexAnchor.map({
                  Self.codexTokenIndexAnchorMatches(
                      $0,
                      fileURL: URL(fileURLWithPath: metadata.path),
                      metadata: metadata)
              }) == true
        else { return nil }
        return targetSize
    }

    /// At physical EOF a matching tail cannot rule out edits to earlier requests.
    /// A frozen target inside an already observed file is still part of the same scan.
    static func canExtendCodexFork(_ cached: CostUsageFileUsage) -> Bool {
        guard cached.codexScanComplete == true, !cached.hasBufferedCodexForkRetryLines,
              let target = cached.codexScanTargetSize, cached.parsedBytes == target, target <= cached.size,
              let anchor = cached.codexTokenIndexAnchor, anchor.indexedBytes == target,
              let saved = cached.codexForkAccountingState, saved.appendContext != nil, !saved.metadata.isSubagentThread,
              let id = cached.sessionId, saved.metadata.sessionId == id,
              let parent = cached.forkedFromId, saved.metadata.forkedFromId == parent,
              saved.metadata.forkTimestamp != nil,
              cached.forkBaselineDependencyKey?.hasPrefix("file|") == true else { return false }
        return target < cached.size || anchor.windowStart == 0
    }

    static func matchesCodexForkPrefix(
        _ cached: CostUsageFileUsage, fileURL: URL, checkCancellation: CancellationCheck?) throws -> Bool
    {
        guard let saved = cached.codexForkAccountingState?.metadata,
              let leaf = try parseCodexSessionMetadata(fileURL: fileURL, checkCancellation: checkCancellation),
              !leaf.isSubagentThread, leaf.sessionId == saved.sessionId, leaf.forkedFromId == saved.forkedFromId,
              leaf.forkTimestamp == saved.forkTimestamp, leaf.historyBaseThreadId == saved.historyBaseThreadId,
              (leaf.requestSessionID ?? leaf.sessionId) ==
              (cached.codexRequestLedgerState?.sessionID ?? cached.sessionId),
              let end = cached.parsedBytes, end > 0,
              let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(end - 1))
            return try handle.read(upToCount: 1)?.first == 0x0A
        } catch {
            return false
        }
    }

    static func isValidatedCodexFrozenTargetTail(
        metadata: CodexFileMetadata,
        cached: CostUsageFileUsage) -> Bool
    {
        let startOffset = cached.parsedBytes ?? cached.size
        guard cached.codexJSONLResumeState == nil,
              cached.codexScanFileId != nil,
              cached.codexScanFileId == metadata.fileId,
              let targetSize = cached.codexScanTargetSize,
              targetSize > 0,
              startOffset == targetSize,
              targetSize < metadata.size,
              cached.codexTokenIndexAnchor?.indexedBytes == startOffset
        else { return false }
        return cached.codexTokenIndexAnchor.map {
            Self.codexTokenIndexAnchorMatches(
                $0,
                fileURL: URL(fileURLWithPath: metadata.path),
                metadata: metadata)
        } == true
    }
}
