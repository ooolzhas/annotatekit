// App and device context recorded on every session: which build (and the checkout it was built
// from), which device, and the appearance settings that change layout (screen size, color scheme,
// Dynamic Type).

#if DEBUG && canImport(UIKit)
#if canImport(AnnotateCore) // the CocoaPods build compiles AnnotateCore into this module
import AnnotateCore
#endif
import UIKit

extension AppInfo {
    /// - Parameter installFile: the `Annotate.install()` call site, so the Mac can route a device's
    ///   Send to the checkout this build came from.
    static func current(installFile: String) -> AppInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        return AppInfo(
            bundleID: Bundle.main.bundleIdentifier,
            name: (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String,
            version: info["CFBundleShortVersionString"] as? String,
            build: info["CFBundleVersion"] as? String,
            installFile: installFile,
            framework: detectedFramework()
        )
    }

    /// "expo", "react-native", or nil for a native app. A device can't read the Mac's package.json,
    /// so this asks the ObjC runtime which framework classes are linked into the app. Expo is
    /// checked first because every Expo app is also a React Native app.
    static func detectedFramework(isLoaded: (String) -> Bool = { NSClassFromString($0) != nil }) -> String? {
        if expoClasses.contains(where: isLoaded) { return "expo" }
        if reactNativeClasses.contains(where: isLoaded) { return "react-native" }
        return nil
    }

    /// ExpoModulesCore / expo, SDK 52-54:
    /// - `EXAppContext`: `@objc(EXAppContext)` on `AppContext`,
    ///   https://github.com/expo/expo/blob/sdk-54/packages/expo-modules-core/ios/Core/AppContext.swift
    ///   (same in sdk-52 and sdk-53)
    /// - `EXAppDelegateWrapper`: the AppDelegate base class,
    ///   https://github.com/expo/expo/blob/sdk-52/packages/expo-modules-core/ios/AppDelegates/EXAppDelegateWrapper.h
    ///   and, from SDK 53, https://github.com/expo/expo/blob/sdk-54/packages/expo/ios/AppDelegates/EXAppDelegateWrapper.h
    private static let expoClasses = ["EXAppContext", "EXAppDelegateWrapper"]

    /// React Native, old architecture and new (bridgeless):
    /// - `RCTBridge`: React-Core, still compiled in bridgeless builds,
    ///   https://github.com/facebook/react-native/blob/main/packages/react-native/React/Base/RCTBridge.h
    /// - `RCTHost`: the bridgeless runtime host (0.74+),
    ///   https://github.com/facebook/react-native/blob/main/packages/react-native/ReactCommon/react/runtime/platform/ios/ReactCommon/RCTHost.h
    /// - `RCTRootViewFactory` (0.74+) and `RCTReactNativeFactory` (0.78+, the Swift AppDelegate template),
    ///   https://github.com/facebook/react-native/tree/main/packages/react-native/Libraries/AppDelegate
    private static let reactNativeClasses = ["RCTBridge", "RCTHost", "RCTRootViewFactory", "RCTReactNativeFactory"]
}

extension DeviceInfo {
    /// - Parameter window: an app window, so the app's own appearance overrides are reflected.
    @MainActor
    static func current(window: UIWindow?) -> DeviceInfo {
        let environment = ProcessInfo.processInfo.environment
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        let traits = window?.traitCollection ?? UITraitCollection.current
        let screen = window?.windowScene?.screen
        #if compiler(>=6.2)
        let orientation: UIInterfaceOrientation?
        if #available(iOS 26.0, *) {
            orientation = window?.windowScene?.effectiveGeometry.interfaceOrientation
        } else {
            orientation = window?.windowScene?.interfaceOrientation
        }
        #else
        let orientation = window?.windowScene?.interfaceOrientation
        #endif
        return DeviceInfo(
            model: environment["SIMULATOR_DEVICE_NAME"] ?? modelName(for: hardwareIdentifier()),
            systemName: UIDevice.current.systemName,
            systemVersion: UIDevice.current.systemVersion,
            isSimulator: isSimulator,
            screen: AnnotationSize(screen?.bounds.size ?? window?.bounds.size ?? .zero),
            scale: Double(screen?.scale ?? traits.displayScale),
            colorScheme: traits.userInterfaceStyle == .dark ? "dark" : "light",
            contentSize: ContentSizeName.short(traits.preferredContentSizeCategory.rawValue),
            orientation: orientationName(orientation)
        )
    }

    static func hardwareIdentifier() -> String {
        if let simulatedModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulatedModel }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func modelName(for identifier: String) -> String {
        // Product types confirmed in Xcode's device catalog and paired iPhones.
        switch identifier {
        case "iPhone16,2": "iPhone 15 Pro Max"
        case "iPhone18,5": "iPhone 17e"
        case "iPhone19,2": "iPhone 18 Pro"
        case "iPhone19,3": "iPhone 18 Pro Max"
        case "iPhone19,4": "iPhone Duo"
        default: identifier
        }
    }

    private static func orientationName(_ orientation: UIInterfaceOrientation?) -> String {
        switch orientation {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        case .landscapeLeft: "landscapeLeft"
        case .landscapeRight: "landscapeRight"
        default: "unknown"
        }
    }
}

/// The device and layout as they were when this screenshot was frozen.
struct CaptureContext: Codable, Sendable {
    enum Display: String, Codable, Sendable { case inner, outer }
    enum FoldAxis: String, Codable, Sendable { case vertical, horizontal }

    struct Hinge: Codable, Sendable {
        enum Position: String, Codable, Sendable { case closed, partiallyOpen, fullyOpen, unknown }
        let position: Position
        let angleDegrees: Int?

        #if compiler(>=6.4.2) // Xcode 27.2 SDK has the hinge and reserved-region APIs.
        @available(iOS 27.1, *)
        @MainActor
        init(_ hinge: UIHinge) {
            switch hinge.status {
            case .closed: position = .closed
            case .partiallyOpen: position = .partiallyOpen
            case .fullyOpen: position = .fullyOpen
            case .unknown: position = .unknown
            @unknown default: position = .unknown
            }
            angleDegrees = hinge.angle.isFinite ? Int((hinge.angle * 180 / .pi).rounded()) : nil
        }
        #endif
    }

    let device: DeviceInfo
    let hardwareIdentifier: String
    let display: Display?
    let hinge: Hinge?
    let foldAxis: FoldAxis?

    @MainActor
    static func current(window: UIWindow?, hinge: Hinge?) -> Self {
        let device = DeviceInfo.current(window: window)
        let hardwareIdentifier = DeviceInfo.hardwareIdentifier()
        let nativeSize = window?.windowScene?.screen.nativeBounds.size
        let isDuo = hardwareIdentifier == "iPhone19,4"
        let nativeShortSide = nativeSize.map { min($0.width, $0.height) }
        let nativeLongSide = nativeSize.map { max($0.width, $0.height) }
        #if compiler(>=6.4.2)
        var hasDivision = false
        var foldAxis: FoldAxis?
        if #available(iOS 27.1, *), let view = window?.rootViewController?.view,
           let division = view.reservedRegions(kind: .division, options: .includeInactive).first {
            hasDivision = true
            if division.isActive {
                foldAxis = division.frame.width >= division.frame.height ? .horizontal : .vertical
            }
        }
        #else
        let hasDivision = false
        let foldAxis: FoldAxis? = nil
        #endif

        let display: Display?
        if isDuo && nativeShortSide == 1398 && nativeLongSide == 2034 {
            display = .outer
        } else if hasDivision || (isDuo && nativeShortSide == 1878 && nativeLongSide == 2670) {
            display = .inner
        } else if hinge?.position == .closed {
            display = .outer
        } else if hinge?.position == .partiallyOpen || hinge?.position == .fullyOpen {
            display = .inner
        } else {
            display = nil
        }
        return Self(device: device, hardwareIdentifier: hardwareIdentifier, display: display, hinge: hinge, foldAxis: foldAxis)
    }

    func matchesLayout(of other: Self) -> Bool {
        hardwareIdentifier == other.hardwareIdentifier && device.orientation == other.device.orientation
            && device.screen == other.device.screen && device.colorScheme == other.device.colorScheme
            && device.contentSize == other.device.contentSize
            && display == other.display && hinge?.position == other.hinge?.position && foldAxis == other.foldAxis
    }

    var summary: String {
        let orientation: String
        switch device.orientation {
        case "landscapeLeft": orientation = "landscape (left)"
        case "landscapeRight": orientation = "landscape (right)"
        case "portraitUpsideDown": orientation = "portrait (upside down)"
        default: orientation = device.orientation
        }
        var fields = [device.model, orientation]
        if let display { fields.append("\(display.rawValue) display") }
        if let hinge {
            switch hinge.position {
            case .closed: fields.append("closed")
            case .partiallyOpen: fields.append("partially folded")
            case .fullyOpen: fields.append("fully open")
            case .unknown: break
            }
            if let angle = hinge.angleDegrees { fields.append("hinge \(angle)°") }
        }
        if let foldAxis { fields.append("\(foldAxis.rawValue) fold") }
        if device.isSimulator { fields.append("Simulator") }
        return fields.joined(separator: " · ")
    }
}
#endif
