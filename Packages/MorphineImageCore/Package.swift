// swift-tools-version: 5.9
import PackageDescription
import Foundation
let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
let path=(try? String(contentsOfFile:root+"/.build/jpeg-library-path",encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) ?? root+"/Vendor/libjpeg/arm64/libjpeg.a"
let package=Package(name:"MorphineImageCore",platforms:[.macOS(.v14)],products:[.library(name:"MorphineImageCore",targets:["MorphineImageCore"])],targets:[
    .target(name:"CPostJPEG",linkerSettings:[.linkedLibrary("z"),.unsafeFlags([path])]),
    .target(name:"MorphineImageCore",dependencies:["CPostJPEG"],path:"Sources/PostEngine")
])
