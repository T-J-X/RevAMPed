#if os(Linux)
/// Literal-only diagnostic copy for the two unmodified Foundation adapters.
/// The Apple targets retain String.LocalizationValue and their bundle lookup.
/// These host checks exercise model state, never translation or typography.
extension String {
    init(localized value: String) { self = value }
}
#endif
