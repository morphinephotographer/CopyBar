// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"CopyBar",platforms:[.macOS(.v14)],products:[.executable(name:"CopyBar",targets:["Grab"])],dependencies:[.package(path:"Packages/MorphineImageCore")],targets:[
    .executableTarget(name:"Grab",dependencies:[.product(name:"MorphineImageCore",package:"MorphineImageCore")],linkerSettings:[
        .linkedFramework("AppKit"),.linkedFramework("Vision"),.linkedFramework("VisionKit"),.linkedFramework("ScreenCaptureKit"),.linkedFramework("Carbon"),.linkedFramework("ServiceManagement")
    ])
])
