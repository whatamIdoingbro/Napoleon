import Foundation

/// Builds the `LaunchCondition` persisted with every launch. Kept separate from
/// the backends so the record is composed exactly once, from the same values
/// the process was started with.
public enum LaunchMetadataFactory {
    /// The condition for one launch: host facts, redacted environment, the
    /// resolved runtime, and the graphics strategy that was actually probed.
    public static func condition(selection: RuntimeSelection,
                                 request: LaunchRequest,
                                 graphics: GraphicsStrategy,
                                 render: LaunchCondition.RenderConfiguration = .unknown,
                                 unknownNotes: [String] = []) -> LaunchCondition {
        let facts = LaunchCondition.hostFacts(environment: request.environment)
        var notes = unknownNotes
        if render.width == nil || render.height == nil {
            notes.append("output resolution is not measured: no launch surface reports it")
        }
        if render.renderScale == nil {
            notes.append("render scale is not measured: Napoleon does not read Wine's backbuffer scale")
        }
        if graphics.kind != .wineBuiltin, graphics.evidence.isEmpty {
            notes.append("graphics strategy \(graphics.id) contributed no verified component")
        }
        return LaunchCondition(
            graphics: graphics,
            render: render,
            macOSVersion: facts.macOSVersion,
            hostArchitecture: facts.hostArchitecture,
            rosettaAvailable: facts.rosettaAvailable,
            environment: facts.environment,
            unknownNotes: notes)
    }

    /// Copies a resolved selection onto a record. Every field is optional on
    /// the record, so "unknown" stays unknown instead of echoing a default.
    public static func apply(_ selection: RuntimeSelection, to record: inout LaunchRecord) {
        record.architecture = selection.architecture
        record.runtimeOrigin = selection.origin
        // §15.56: no runtime identity fields survive, because Napoleon
        // publishes no runtime of its own. They stay nil — unknown, not
        // "probably Wine".
    }
}
