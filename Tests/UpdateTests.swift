import AppKit

func testUpdateFiles() throws {
    let fm = FileManager.default
    let temp = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build/test-" + UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let installed = temp.appendingPathComponent("CropTack.app")
    try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: installed)
    let next = URL(fileURLWithPath: CommandLine.arguments[3])
    let version = try LocalUpdate.verify(next, against: installed)
    if CommandLine.arguments.count == 5 {
        let other = URL(fileURLWithPath: CommandLine.arguments[4])
        do {
            _ = try LocalUpdate.verify(other, against: installed)
            check(false, "reject another app identifier")
        } catch LocalUpdate.Failure.invalid {}
    }
    let staging = try LocalUpdate.stage(next, for: installed, version: version)
    let before = try LocalUpdate.verify(installed, against: installed)
    check(version.build > before.build, "test a newer release")
    print("Upgrade", before.name, before.build, "->", version.name, version.build)
    try LocalUpdate.swap(staging, installed)
    let updated = try LocalUpdate.verify(installed, against: next)
    check(updated.build == version.build, "atomic upgrade")
    try LocalUpdate.swap(staging, installed)
    let restored = try LocalUpdate.verify(installed, against: next)
    check(restored.build == before.build, "rollback")
    try Data("tampered".utf8).write(
        to: staging.appendingPathComponent("Contents/Resources/en.lproj/Localizable.strings"))
    do {
        _ = try LocalUpdate.verify(staging, against: installed); check(false, "reject tampered copy")
    } catch LocalUpdate.Failure.invalid {}
    print("Signed staging, upgrade, rollback and tamper rejection PASS")
}
