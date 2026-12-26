/// Distinct abstract flow compositions, shared by the native visualizer surfaces.
public enum PrismVisualizerStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case luminousSilk, chromaticEstuary, orbitLoom, prismTide, velvetVortex
    case auroraLattice, liquidPetals, neonDelta, haloDrift, moltenTopography
    case ribbonNebula, glassCurrent, colorKintsugi, sonarBloom, gravityInk
    case chromaTesseract, satinDunes, pulseMosaic, polarFlame, iridescentWake

    public var id: String { rawValue }

    /// The name shown in the native design picker.
    public var displayName: String {
        switch self {
        case .luminousSilk: "Luminous Silk"
        case .chromaticEstuary: "Chromatic Estuary"
        case .orbitLoom: "Orbit Loom"
        case .prismTide: "Prism Tide"
        case .velvetVortex: "Velvet Vortex"
        case .auroraLattice: "Aurora Lattice"
        case .liquidPetals: "Liquid Petals"
        case .neonDelta: "Neon Delta"
        case .haloDrift: "Halo Drift"
        case .moltenTopography: "Molten Topography"
        case .ribbonNebula: "Ribbon Nebula"
        case .glassCurrent: "Glass Current"
        case .colorKintsugi: "Color Kintsugi"
        case .sonarBloom: "Sonar Bloom"
        case .gravityInk: "Gravity Ink"
        case .chromaTesseract: "Chroma Tesseract"
        case .satinDunes: "Satin Dunes"
        case .pulseMosaic: "Pulse Mosaic"
        case .polarFlame: "Polar Flame"
        case .iridescentWake: "Iridescent Wake"
        }
    }

    /// Describes the composition without implying measured frequencies or detected beats.
    public var shortDescription: String {
        switch self {
        case .luminousSilk: "Fine folds sweep through layered silk."
        case .chromaticEstuary: "Soft braided streams meet and separate."
        case .orbitLoom: "Offset orbital threads weave around each other."
        case .prismTide: "Broad curved sheets drift like coloured tides."
        case .velvetVortex: "Soft clouds curl around an off-centre eye."
        case .auroraLattice: "Luminous filaments cross in a flowing weave."
        case .liquidPetals: "An organic bloom opens into curling petals."
        case .neonDelta: "Bright channels fork across the colour field."
        case .haloDrift: "Asymmetric halo arcs drift past each other."
        case .moltenTopography: "Glowing contour terraces bend and flow."
        case .ribbonNebula: "Diagonal ribbons gather into soft nebular wisps."
        case .glassCurrent: "Curved caustic patterns suggest flowing refraction."
        case .colorKintsugi: "Irregular colour cells meet along luminous seams."
        case .sonarBloom: "Eccentric elliptical ripples expand and overlap."
        case .gravityInk: "Clouded ink plumes rise through twisting channels."
        case .chromaTesseract: "Translucent projected planes turn and intersect."
        case .satinDunes: "Layered sloping dunes carry a soft moving sheen."
        case .pulseMosaic: "Rounded colour cells flow along curved boundaries."
        case .polarFlame: "Asymmetric columns curl into tapered flames."
        case .iridescentWake: "Curved comet-like wakes trail through colour."
        }
    }

    /// Fixed shader ABI indices; independent of display names and persisted identifiers.
    var shaderIndex: Int {
        switch self {
        case .luminousSilk: 0
        case .chromaticEstuary: 1
        case .orbitLoom: 2
        case .prismTide: 3
        case .velvetVortex: 4
        case .auroraLattice: 5
        case .liquidPetals: 6
        case .neonDelta: 7
        case .haloDrift: 8
        case .moltenTopography: 9
        case .ribbonNebula: 10
        case .glassCurrent: 11
        case .colorKintsugi: 12
        case .sonarBloom: 13
        case .gravityInk: 14
        case .chromaTesseract: 15
        case .satinDunes: 16
        case .pulseMosaic: 17
        case .polarFlame: 18
        case .iridescentWake: 19
        }
    }
}
