#!/usr/bin/env python3
"""Writes Louppe.xcodeproj. Folders are synchronized groups, so new files need no change here."""
import pathlib, hashlib

root = pathlib.Path(__file__).resolve().parent.parent
def uid(name): return hashlib.md5(name.encode()).hexdigest()[:24].upper()

BUNDLE = "com.alexandermarkin.louppe"  # the Mac app's, because both share one App Store record
targets = [  # name, folder, product, product type, settings
    ("Louppe", "Louppe", "Louppe.app", "com.apple.product-type.application", {
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE,
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "INFOPLIST_KEY_CFBundleDisplayName": "Louppe",
        "INFOPLIST_KEY_NSPhotoLibraryUsageDescription": "Louppe shows your photos and videos so you can choose the ones to keep, and adds your picks to albums. It can import photos and videos from a card or camera. It never edits them, and deletes only what you tell it to, after iOS has asked you.",
        "INFOPLIST_KEY_NSCameraUsageDescription": "Louppe shows the photos and videos on a connected camera or card reader so you can choose which to import. It never changes them, and it does not take pictures.",
        "INFOPLIST_KEY_PHPhotoLibraryPreventAutomaticLimitedAccessAlert": "YES",
        "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption": "NO",
        "INFOPLIST_FILE": "Windows.plist",
        "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone": "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad": "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
    }),
    ("LouppeTests", "LouppeTests", "LouppeTests.xctest", "com.apple.product-type.bundle.unit-test", {
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE + ".tests",
        "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/Louppe.app/Louppe",
        "BUNDLE_LOADER": "$(TEST_HOST)",
    }),
    ("LouppeUITests", "LouppeUITests", "LouppeUITests.xctest", "com.apple.product-type.bundle.ui-testing", {
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE + ".uitests",
        "TEST_TARGET_NAME": "Louppe",
    }),
]
common = {
    "SDKROOT": "iphoneos", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator", "TARGETED_DEVICE_FAMILY": "1,2",
    "IPHONEOS_DEPLOYMENT_TARGET": "26.0", "SWIFT_VERSION": "6.0", "GENERATE_INFOPLIST_FILE": "YES",
    # Simulators get a local signature without a team, which Apple's test shop asks for. For a phone, Xcode signs
    # once a team is chosen; none is set here.
    "CODE_SIGN_STYLE": "Automatic", "DEVELOPMENT_TEAM": "", "CODE_SIGN_IDENTITY[sdk=iphonesimulator*]": "-",
    "PRODUCT_NAME": "$(TARGET_NAME)", "MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "1",
    "ENABLE_USER_SCRIPT_SANDBOXING": "YES", "SWIFT_EMIT_LOC_STRINGS": "NO",
    "SWIFT_TREAT_WARNINGS_AS_ERRORS": "NO", "ALWAYS_SEARCH_USER_PATHS": "NO", "ONLY_ACTIVE_ARCH": "YES", "ARCHS": "arm64",
}
per_config = {
    "Debug": {"SWIFT_OPTIMIZATION_LEVEL": "-Onone", "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG", "DEBUG_INFORMATION_FORMAT": "dwarf", "ENABLE_TESTABILITY": "YES"},
    # As fast as Release, with the switches that only tests may use.
    "Testing": {"SWIFT_OPTIMIZATION_LEVEL": "-O", "SWIFT_COMPILATION_MODE": "wholemodule", "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG", "DEBUG_INFORMATION_FORMAT": "dwarf", "ENABLE_TESTABILITY": "YES"},
    "Release": {"SWIFT_OPTIMIZATION_LEVEL": "-O", "SWIFT_COMPILATION_MODE": "wholemodule", "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym", "ENABLE_TESTABILITY": "NO"},
}

objects = {}
def add(key, isa, **fields):
    objects[uid(key)] = {"isa": isa, **fields}
    return uid(key)
def configs(owner, extra):
    ids = [add(f"{owner}-{c}", "XCBuildConfiguration", name=c, buildSettings={**extra, **(s if owner == "project" else {})}) for c, s in per_config.items()]
    return add(f"{owner}-configs", "XCConfigurationList", buildConfigurations=ids, defaultConfigurationIsVisible="0", defaultConfigurationName="Release")

target_ids, groups, products = [], [], []
for name, folder, product, kind, settings in targets:
    groups.append(add(f"{name}-group", "PBXFileSystemSynchronizedRootGroup", path=folder, sourceTree="<group>"))
    products.append(add(f"{name}-product", "PBXFileReference", path=product, sourceTree="BUILT_PRODUCTS_DIR", includeInIndex="0",
                        explicitFileType="wrapper.application" if product.endswith(".app") else "wrapper.cfbundle"))
    phases = [add(f"{name}-{p}", f"PBX{p}BuildPhase", buildActionMask="2147483647", files=[], runOnlyForDeploymentPostprocessing="0")
              for p in ("Sources", "Frameworks", "Resources")]
    dependencies = []
    if name != "Louppe":
        proxy = add(f"{name}-proxy", "PBXContainerItemProxy", containerPortal=uid("project"), proxyType="1",
                    remoteGlobalIDString=uid("Louppe-target"), remoteInfo="Louppe")
        dependencies = [add(f"{name}-dependency", "PBXTargetDependency", target=uid("Louppe-target"), targetProxy=proxy)]
    target_ids.append(add(f"{name}-target", "PBXNativeTarget", name=name, productName=name, productReference=products[-1], productType=kind,
                          buildPhases=phases, buildRules=[], dependencies=dependencies, fileSystemSynchronizedGroups=[groups[-1]],
                          buildConfigurationList=configs(name, settings)))
product_group = add("products", "PBXGroup", name="Products", children=products, sourceTree="<group>")
main = add("main", "PBXGroup", children=groups + [product_group], sourceTree="<group>")
add("project", "PBXProject", attributes={"BuildIndependentTargetsInParallel": "1", "LastUpgradeCheck": "2730"}, buildConfigurationList=configs("project", common),
    developmentRegion="en", hasScannedForEncodings="0", knownRegions=["en", "Base"], mainGroup=main, preferredProjectObjectVersion="77",
    productRefGroup=product_group, projectDirPath="", projectRoot="", targets=target_ids)

def plist(value, depth=0):
    pad = "\t" * (depth + 1)
    if isinstance(value, dict):
        return "{\n" + "".join(f'{pad}{quote(k)} = {plist(v, depth + 1)};\n' for k, v in value.items()) + "\t" * depth + "}"
    if isinstance(value, list):
        return "(\n" + "".join(f"{pad}{plist(v, depth + 1)},\n" for v in value) + "\t" * depth + ")"
    return quote(value)
def quote(text): return '"' + str(text).replace("\\", "\\\\").replace('"', '\\"') + '"'

project = root / "Louppe.xcodeproj"
(project / "xcshareddata/xcschemes").mkdir(parents=True, exist_ok=True)
(project / "project.pbxproj").write_text("// !$*UTF8*$!\n" + plist(
    {"archiveVersion": "1", "classes": {}, "objectVersion": "77", "objects": objects, "rootObject": uid("project")}) + "\n")

def ref(name, product):
    return (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(name + "-target")}" '
            f'BuildableName="{product}" BlueprintName="{name}" ReferencedContainer="container:Louppe.xcodeproj"/>')
(project / "xcshareddata/xcschemes/Louppe.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2730" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
    <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref("Louppe", "Louppe.app")}</BuildActionEntry>
  </BuildActionEntries></BuildAction>
  <TestAction buildConfiguration="Testing" shouldUseLaunchSchemeArgsEnv="YES"><Testables>
    <TestableReference skipped="NO" parallelizable="NO">{ref("LouppeTests", "LouppeTests.xctest")}</TestableReference>
    <TestableReference skipped="NO" parallelizable="NO">{ref("LouppeUITests", "LouppeUITests.xctest")}</TestableReference>
  </Testables></TestAction>
  <LaunchAction buildConfiguration="Release"><BuildableProductRunnable runnableDebuggingMode="0">{ref("Louppe", "Louppe.app")}</BuildableProductRunnable></LaunchAction>
</Scheme>
''')
