// Build tool: compiles the Core ML package to .mlmodelc (Command Line Tools ship no coremlcompiler).
import CoreML
import Foundation
let args = CommandLine.arguments
let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
let dest = URL(fileURLWithPath: args[2])
try? FileManager.default.removeItem(at: dest)
try FileManager.default.moveItem(at: compiled, to: dest)
