import EditHost
import Foundation

let loader = EditorRuntimeLoader.shared
do {
    let info = try loader.readBuildInfo()
    let runtime = try loader.makeRuntime(from: info)
    loader.install(runtime, buildInfo: info)
    try runtime.run()
} catch {
    FileHandle.standardError.write(Data("Edit: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
