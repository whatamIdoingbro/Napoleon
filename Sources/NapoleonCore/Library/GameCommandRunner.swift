import Foundation

/// Executes parsed `game` commands through the same `GameLibraryService` the
/// app UI uses. Filesystem work happens only inside `GameLibraryStore`.
public enum GameCommandRunner {
    public static func run(_ command: GameCommand,
                           service: GameLibraryService? = nil) async -> GameCommandOutput {
        if command.action == .help { return command.helpOutput }
        if let parseError = command.parseError {
            return .failure(parseError + "\n\n" + GameCommand.usage, code: 64)
        }
        let service = service ?? GameLibraryService(
            store: GameLibraryStore(directory: command.libraryPath.map {
                URL(filePath: NSString(string: $0).expandingTildeInPath, directoryHint: .isDirectory)
            }))
        switch command.action {
        case .add: return await add(command, service: service)
        case .list: return await list(command, service: service)
        case .inspect: return await inspect(command, service: service)
        case .configure: return await configure(command, service: service)
        case .remove: return await remove(command, service: service)
        case .resolve: return await resolve(command, service: service)
        case .unknown(let verb):
            return .failure("Unknown game command " + verb + ".\n\n" + GameCommand.usage, code: 64)
        case .help: return command.helpOutput
        }
    }

    // MARK: add

    static func add(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        guard let path = command.executablePath, let backend = command.backend else {
            return .failure("game add requires --exe <path> and --backend wine|xbox-gdk", code: 64)
        }
        let absolute = Self.absolute(path)
        do {
            if command.runtimePreference != nil {
                return .failure("--runtime was removed in §15.56: Napoleon no longer manages a\nWine runtime, so there is nothing to select. Nothing was changed.", code: 64)
            }
            let entry = command.registerOnly
                ? try await service.register(executablePath: absolute,
                                             backend: backend,
                                             displayName: command.name
                                                 ?? URL(filePath: absolute).deletingPathExtension().lastPathComponent,
                                             workingDirectory: command.workingDirectory ?? "",
                                             launchArguments: command.launchArguments ?? [],
                                             environmentOverrides: command.environmentOverrides ?? [:],
                                             notes: command.notes ?? "")
                : try await service.add(executablePath: absolute,
                                        backend: backend,
                                        displayName: command.name,
                                        runtimePreference: command.runtimePreference ?? nil,
                                        workingDirectory: command.workingDirectory ?? "",
                                        launchArguments: command.launchArguments ?? [],
                                        environmentOverrides: command.environmentOverrides ?? [:],
                                        notes: command.notes ?? "")
            if command.json {
                return GameCommandOutput(text: encodeJSON(entryPayload(entry)))
            }
            var lines: [String] = []
            lines.append("Added to the game library: " + entry.displayName)
            lines.append("  ID:        " + entry.id.uuidString)
            lines.append("  Executable:" + " " + entry.executablePath)
            lines.append("  Detected:  " + entry.detectedFormat + " · " + entry.detectedArchitecture)
            lines.append("  Backend:   " + entry.backend.displayName)
            lines.append("  Arguments: " + (entry.launchArguments.isEmpty ? "none" : entry.launchArguments.joined(separator: " ")))
            lines.append("")
            lines.append("Nothing was launched. Inspect it with `napoleon game inspect " + entry.id.uuidString + "`.")
            return GameCommandOutput(text: lines.joined(separator: "\n"))
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: list

    static func list(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        do {
            let games = try await service.games()
            let backends = await Self.backendInfos()
            if command.json {
                var payload: [String: Any] = [
                    "libraryPath": service.store.fileURL.path,
                    "count": games.count,
                    "games": games.map { entryPayload($0) },
                ]
                payload["backends"] = backends.map { info -> [String: Any] in
                    ["id": info.id, "name": info.name, "status": info.status.rawValue]
                }
                return GameCommandOutput(text: encodeJSON(payload))
            }
            guard !games.isEmpty else {
                return GameCommandOutput(text: "No games saved yet. Add one with:\n  napoleon game add --exe <path> --backend xbox-gdk")
            }
            var lines: [String] = ["Napoleon game library", ""]
            for entry in games {
                lines.append(entry.displayName + "  [" + entry.id.uuidString + "]")
                lines.append("  Executable:  " + entry.executablePath)
                lines.append("  Detected:    " + entry.detectedFormat + " · " + entry.detectedArchitecture)
                lines.append("  Backend:     " + entry.backend.displayName)
                lines.append("  Runtime:     none (Napoleon manages no compatibility runtime)")
                lines.append("  Last launch: " + Self.lastLaunchLine(entry))
                lines.append("")
            }
            lines.append("Nothing was launched. `napoleon game resolve <id>` shows what a launch would use.")
            return GameCommandOutput(text: lines.joined(separator: "\n"))
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: inspect

    static func inspect(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        do {
            let entry = try await service.game(idString: command.target ?? "")
            let inspection = service.inspect(entry.executablePath)
            let backends = await Self.backendInfos()
            let plan = await service.plan(for: entry, backends: backends)
            if command.json {
                var payload = entryPayload(entry)
                payload["inspection"] = Self.inspectionPayload(inspection)
                payload["plan"] = Self.planPayload(plan)
                payload["backends"] = GameBackendChoice.allCases.map { choice in
                    Self.availabilityPayload(GameBackendChoice.availability(backends.first { $0.id == choice.backendID },
                                                                         for: choice))
                }
                return GameCommandOutput(text: encodeJSON(payload), exitCode: plan.isPreparable ? 0 : 1)
            }
            var lines: [String] = []
            lines.append(entry.displayName + "  [" + entry.id.uuidString + "]")
            lines.append("  Executable:  " + entry.executablePath)
            lines.append("  File name:   " + entry.executableFileName)
            lines.append("  Saved facts: " + entry.detectedFormat + " · " + entry.detectedArchitecture
                         + (entry.peFormat.map { " · " + $0 } ?? ""))
            let storage = service.launch.paths.probe(entry.executableURL)
            lines.append("  Storage:     " + storage.state.label
                + (storage.volumeName.map { " (" + $0 + ")" } ?? "") + (storage.isExternalVolume ? " · external" : ""))
            lines.append("  On disk now: " + (storage.state.isStorageProblem
                ? storage.state.label.lowercased()
                : Self.inspectionLine(inspection)))
            if let problem = inspection.problem {
                lines.append("  Problem:     " + problem.message)
            }
            let evidence = inspection.consoleEvidence
            lines.append("  GDK markers: " + (evidence.isEmpty
                ? "none found (evidence only; the backend is your choice)"
                : evidence.joined(separator: ", ") + " (evidence only; the backend is your choice)"))
            lines.append("  Backend:     " + entry.backend.displayName)
            lines.append("  Target:      " + Self.targetLine(plan))
            lines.append("  Working dir: " + entry.workingDirectoryLabel)
            lines.append("  Arguments:   " + (entry.launchArguments.isEmpty ? "none" : entry.launchArguments.joined(separator: " ")))
            lines.append("  Environment: " + (entry.environmentOverrides.isEmpty
                ? "none"
                : entry.redactedEnvironment.keys.sorted().map { key in
                    key + "=" + (entry.redactedEnvironment[key] ?? "") }.joined(separator: ", ")))
            if !entry.notes.isEmpty {
                lines.append("  Notes:       " + entry.notes)
            }
            lines.append("  Created:     " + Self.dateLine(entry.createdAt))
            lines.append("  Modified:    " + Self.dateLine(entry.modifiedAt))
            lines.append("  Last launch: " + Self.lastLaunchLine(entry))
            lines.append("")
            lines.append("Launch conditions")
            for condition in plan.conditions {
                lines.append("  · " + condition)
            }
            if let blocker = plan.blocker {
                lines.append("")
                lines.append("This game cannot be launched now:")
                lines.append("  " + blocker.message)
            }
            lines.append("")
            lines.append("Nothing was launched.")
            return GameCommandOutput(text: lines.joined(separator: "\n"),
                                     exitCode: plan.isPreparable ? 0 : 1)
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: configure

    static func configure(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        do {
            let current = try await service.game(idString: command.target ?? "")
            // A proposed runtime is validated before anything is written, so a
            // refused value leaves the stored entry exactly as it was.
            if command.runtimePreference != nil {
                return .failure("--runtime was removed in §15.56: Napoleon manages no Wine\nruntime, so there is nothing to select. Nothing was changed.", code: 64)
            }
            let updated = try await service.configure(current.id,
                                                      displayName: command.name,
                                                      backend: command.backend,
                                                      runtimePreference: command.runtimePreference,
                                                      workingDirectory: command.workingDirectory,
                                                      launchArguments: command.launchArguments,
                                                      environmentOverrides: command.environmentOverrides,
                                                      notes: command.notes)
            if command.json {
                return GameCommandOutput(text: encodeJSON(entryPayload(updated)))
            }
            return GameCommandOutput(text: "Updated " + updated.displayName + "  [" + updated.id.uuidString + "]")
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: remove

    static func remove(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        do {
            let removed = try await service.remove(try UUID(uuidString: command.target ?? "")
                ?? UUID())
            if command.json {
                return GameCommandOutput(text: encodeJSON(entryPayload(removed)))
            }
            var lines = ["Removed from the game library: " + removed.displayName]
            lines.append("  Executable: " + removed.executablePath)
            lines.append("The executable and its folder were not modified.")
            return GameCommandOutput(text: lines.joined(separator: "\n"))
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: resolve

    static func resolve(_ command: GameCommand, service: GameLibraryService) async -> GameCommandOutput {
        do {
            let entry = try await service.game(idString: command.target ?? "")
            let backends = await Self.backendInfos()
            let plan = await service.plan(for: entry, backends: backends)
            if command.json {
                return GameCommandOutput(text: encodeJSON(planPayload(plan)),
                                         exitCode: plan.isPreparable ? 0 : 1)
            }
            var lines: [String] = []
            lines.append("Launch resolution for " + entry.displayName)
            lines.append("  Backend:     " + plan.backendAvailability.backendName
                         + " (" + plan.backendAvailability.readiness.label + ")")
            lines.append("  Target:      " + Self.targetLine(plan))
            if let blocker = plan.blocker {
                lines.append("  Result:      refused")
                lines.append("  Reason:      " + blocker.message)
            } else {
                lines.append("  Result:      launch would be prepared")
            }
            lines.append("")
            lines.append(contentsOf: plan.conditions.map { "  · " + $0 })
            lines.append("")
            lines.append("Nothing was launched: this command only resolves launch conditions.")
            return GameCommandOutput(text: lines.joined(separator: "\n"),
                                     exitCode: plan.isPreparable ? 0 : 1)
        } catch let error as GameLibraryError {
            return failure(error, json: command.json)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: Shared facts

    /// The live backend catalogue, refreshed before it is reported. §6E: a
    /// default-constructed backend says nothing about availability, so the CLI
    /// builds the same catalogue the application uses and awaits detection.
    @MainActor
    static func backendInfos() async -> [BackendInfo] {
        let execution = ExecutionManager()
        await execution.prepare()
        return execution.backendInfos()
    }

    static func targetLine(_ plan: GameLaunchPlan) -> String {
        plan.backend.displayName + " (Napoleon manages no compatibility runtime)"
    }

    static func lastLaunchLine(_ entry: GameEntry) -> String {
        guard let last = entry.lastLaunch else { return "never attempted" }
        var text = last.state
        if let reason = last.failureReason { text += " — " + reason }
        if let pid = last.pid, let exitCode = last.exitCode {
            text += " (pid " + String(pid) + ", exit " + String(exitCode) + ")"
        } else if let pid = last.pid {
            text += " (pid " + String(pid) + ")"
        }
        return text + " · " + dateLine(last.date)
    }

    static func inspectionLine(_ inspection: ExecutableInspection) -> String {
        if let problem = inspection.problem { return "unusable (" + problem.rawValue + ") — " + problem.message }
        var parts = [inspection.formatLabel, inspection.architectureLabel, inspection.fileSizeLabel]
        if let peFormat = inspection.peFormat { parts.append(peFormat) }
        parts.append(inspection.subsystemLabel)
        return parts.joined(separator: " · ")
    }

    static func dateLine(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }

    static func absolute(_ path: String) -> String {
        let expanded = NSString(string: path).expandingTildeInPath
        return expanded.hasPrefix("/") ? expanded
            : URL(filePath: FileManager.default.currentDirectoryPath)
                .appending(path: expanded).path
    }

    static func failure(_ error: GameLibraryError, json: Bool) -> GameCommandOutput {
        if json {
            return GameCommandOutput(text: encodeJSON(["code": error.code,
                                                       "message": error.errorDescription ?? error.code]),
                                     exitCode: 1)
        }
        return .failure(error.errorDescription ?? error.code)
    }

    // MARK: Payloads

    static func entryPayload(_ entry: GameEntry) -> [String: Any] {
        [
            "id": entry.id.uuidString,
            "name": entry.displayName,
            "executablePath": entry.executablePath,
            "executableFileName": entry.executableFileName,
            "detectedFormat": entry.detectedFormat,
            "detectedArchitecture": entry.detectedArchitecture,
            "peFormat": entry.peFormat ?? NSNull(),
            "peMachine": entry.peMachine.map { Int($0) } ?? NSNull(),
            "windowsArchs": entry.windowsArchs,
            "backend": entry.backend.rawValue,
            "backendName": entry.backend.displayName,
            "runtimePreference": entry.runtimePreference ?? NSNull(),
            "workingDirectory": entry.workingDirectory,
            "resolvedWorkingDirectory": entry.resolvedWorkingDirectory,
            "arguments": entry.launchArguments,
            "environment": entry.redactedEnvironment,
            "notes": entry.notes,
            "createdAt": dateLine(entry.createdAt),
            "modifiedAt": dateLine(entry.modifiedAt),
            "lastLaunch": entry.lastLaunch.map { last -> [String: Any] in
                [
                    "date": dateLine(last.date),
                    "state": last.state,
                    "pid": last.pid.map { Int($0) } ?? NSNull(),
                    "exitCode": last.exitCode.map { Int($0) } ?? NSNull(),
                    "runtimeID": last.runtimeID ?? NSNull(),
                    "runtimeDescription": last.runtimeDescription,
                    "backendID": last.backendID,
                    "failureReason": last.failureReason ?? NSNull(),
                ] } ?? NSNull(),
        ]
    }

    static func inspectionPayload(_ inspection: ExecutableInspection) -> [String: Any] {
        [
            "path": inspection.path,
            "fileName": inspection.fileName,
            "fileSize": inspection.fileSize,
            "hasValidPESignature": inspection.hasValidPESignature,
            "format": inspection.format.rawValue,
            "architecture": inspection.architectureLabel,
            "peFormat": inspection.peFormat ?? NSNull(),
            "machine": inspection.machine.map { Int($0) } ?? NSNull(),
            "subsystem": inspection.subsystem.map { Int($0) } ?? NSNull(),
            "subsystemLabel": inspection.subsystemLabel,
            "windowsArchs": inspection.windowsArchs,
            "imports": inspection.imports,
            "consoleEvidence": inspection.consoleEvidence,
            "problem": inspection.problem?.rawValue ?? NSNull(),
            "problemMessage": inspection.problem?.message ?? NSNull(),
        ]
    }

    static func availabilityPayload(_ availability: BackendAvailability) -> [String: Any] {
        [
            "backendID": availability.backendID,
            "backendName": availability.backendName,
            "readiness": availability.readiness.rawValue,
            "readinessLabel": availability.readiness.label,
            "permitsLaunch": availability.readiness.permitsLaunch,
            "legacyDependency": availability.legacyDependency ?? NSNull(),
            "details": availability.details,
        ]
    }

    static func planPayload(_ plan: GameLaunchPlan) -> [String: Any] {
        [
            "gameID": plan.gameID.uuidString,
            "name": plan.displayName,
            "executablePath": plan.executablePath,
            "backend": plan.backend.rawValue,
            "backendID": plan.backend.backendID,
            "readiness": plan.backendAvailability.readiness.rawValue,
            "legacyDependency": plan.backendAvailability.legacyDependency ?? NSNull(),
            "runtimeSource": plan.runtimeSource.rawValue,
            "preparable": plan.isPreparable,
            "blocker": plan.blocker?.message ?? NSNull(),
            "conditions": plan.conditions,
            "launched": false,
        ]
    }

    static func encodeJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}