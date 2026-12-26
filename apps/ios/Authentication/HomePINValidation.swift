/// Validates the Plex Home PIN shape without normalizing, storing or logging the secret.
enum HomePINValidation {
    static func accepts(_ value: String) -> Bool {
        value.utf8.count == 4 && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}
