/// S6's read-only Store section order. Purchase authority deliberately does
/// not enter this projection.
public enum StoreSectionKind: Int, CaseIterable, Equatable, Sendable {
    case featured
    case apps
    case assistants
    case skills
    case pets
}

