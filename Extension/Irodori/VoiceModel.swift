import Foundation

enum VoiceModel {
    static func make() throws -> any SpeechEngine {
        guard let directory = IrodoriSynthesizer.installed() else { throw CocoaError(.fileNoSuchFile) }
        return IrodoriSynthesizer(directory: directory)
    }
}
