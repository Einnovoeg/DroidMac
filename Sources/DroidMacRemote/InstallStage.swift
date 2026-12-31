import Foundation

/// Human wording for Mac.apk's install stages. Lives in the shared core
/// because both the GUI and the headless host report progress.
public enum InstallStage {
    public static func human(_ stage: String) -> String {
        switch stage {
        case "bundle":     return "Creating the app bundle"
        case "prepared":   return "Preparing the package"
        case "authorized": return "Authorized"
        case "extracted":  return "Extracting the app"
        case "retained":   return "Storing the package"
        case "registered": return "Registering with macOS"
        case "finalized":  return "Adding the name and icon"
        case "installed":  return "Finishing up"
        default:
            if stage.hasPrefix("extract-") {
                return "Extracting \(stage.dropFirst("extract-".count))"
            }
            guard !stage.isEmpty else { return "Working" }
            return stage.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }
}
