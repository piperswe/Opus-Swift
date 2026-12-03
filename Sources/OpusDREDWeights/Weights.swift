import Foundation

package enum DREDWeights {
    package static func load() throws -> Data {
        guard let url = Bundle.module.url(forResource: "weights", withExtension: "bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
