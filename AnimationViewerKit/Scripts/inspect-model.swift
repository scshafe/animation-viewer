// Prints what SceneKit finds in a USDZ: run by CI on the placeholder model
// (docs/design-3d.md, part 8), on a Mac:
//   swift AnimationViewerKit/Scripts/inspect-model.swift <file.usdz>
import Foundation
import SceneKit

guard CommandLine.arguments.count == 2 else {
    print("usage: inspect-model.swift <file.usdz>")
    exit(2)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let scene: SCNScene
do {
    scene = try SCNScene(url: url, options: nil)
} catch {
    print("FAIL: SceneKit could not read the file: \(error)")
    exit(1)
}
var geometries = 0, skinners = 0, morphers = 0, players = 0
scene.rootNode.enumerateHierarchy { node, _ in
    var line = "node \"\(node.name ?? "")\""
    if let geometry = node.geometry {
        geometries += 1
        line += " geometry, materials: " + geometry.materials.map { $0.name ?? "?" }.joined(separator: ",")
        if let first = geometry.materials.first {
            line += " doubleSided=\(first.isDoubleSided) emissionIsColor=\(first.emission.contents is CGColor || first.emission.contents is NSColor)"
        }
    }
    if node.skinner != nil { skinners += 1; line += " skinned" }
    if let morpher = node.morpher { morphers += 1; line += " morpher targets=\(morpher.targets.count)" }
    for key in node.animationKeys {
        if let player = node.animationPlayer(forKey: key) {
            players += 1
            line += " animation duration=\(player.animation.duration)"
        }
    }
    print(line)
}
print("geometries=\(geometries) skinned=\(skinners) morphers=\(morphers) animationPlayers=\(players)")
