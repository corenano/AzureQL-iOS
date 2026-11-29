#!/usr/bin/env python3
"""Generate AzureQL.xcodeproj/project.pbxproj with classic file references."""
import hashlib
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "AzureQL")

def uid(seed: str) -> str:
    return hashlib.md5(seed.encode()).hexdigest()[:24].upper()

swift_files = []
for dirpath, _, files in os.walk(SRC):
    for f in files:
        if f.endswith(".swift"):
            rel = os.path.relpath(os.path.join(dirpath, f), ROOT)
            swift_files.append(rel)
swift_files.sort()

resources = [
    "AzureQL/Assets.xcassets",
    "AzureQL/LaunchScreen.storyboard",
]

# Object IDs
proj_id = uid("project")
target_id = uid("target")
sources_phase = uid("sources")
resources_phase = uid("resources")
frameworks_phase = uid("frameworks")
main_group = uid("maingroup")
azureql_group = uid("azureqlgroup")
products_group = uid("products")
product_ref = uid("product")
proj_config_list = uid("projconfiglist")
target_config_list = uid("targetconfiglist")
proj_debug = uid("projdebug")
proj_release = uid("projrelease")
target_debug = uid("targetdebug")
target_release = uid("targetrelease")

file_refs = {}
build_files = {}
for rel in swift_files + resources:
    file_refs[rel] = uid("ref:" + rel)
    build_files[rel] = uid("build:" + rel)

frameworks = ["Charts", "Network", "Security", "CryptoKit"]
fw_refs = {fw: uid("fwref:" + fw) for fw in frameworks}
fw_builds = {fw: uid("fwbuild:" + fw) for fw in frameworks}

def filetype(rel: str) -> str:
    if rel.endswith(".swift"): return "sourcecode.swift"
    if rel.endswith(".xcassets"): return "folder.assetcatalog"
    if rel.endswith(".storyboard"): return "file.storyboard"
    return "text"

lines = []
lines.append("// !$*UTF8*$!")
lines.append("{")
lines.append("\tarchiveVersion = 1;")
lines.append("\tclasses = {")
lines.append("\t};")
lines.append("\tobjectVersion = 56;")
lines.append("\tobjects = {")
lines.append("")

# PBXBuildFile
lines.append("/* Begin PBXBuildFile section */")
for rel in swift_files:
    lines.append(f"\t\t{build_files[rel]} /* {os.path.basename(rel)} in Sources */ = {{isa = PBXBuildFile; fileRef = {file_refs[rel]} /* {os.path.basename(rel)} */; }};")
for rel in resources:
    lines.append(f"\t\t{build_files[rel]} /* {os.path.basename(rel)} in Resources */ = {{isa = PBXBuildFile; fileRef = {file_refs[rel]} /* {os.path.basename(rel)} */; }};")
for fw in frameworks:
    lines.append(f"\t\t{fw_builds[fw]} /* {fw}.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {fw_refs[fw]} /* {fw}.framework */; }};")
lines.append("/* End PBXBuildFile section */")
lines.append("")

# PBXFileReference
lines.append("/* Begin PBXFileReference section */")
for rel in swift_files + resources:
    name = os.path.basename(rel)
    lines.append(f'\t\t{file_refs[rel]} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {filetype(rel)}; path = {name}; sourceTree = "<group>"; }};')
for fw in frameworks:
    lines.append(f'\t\t{fw_refs[fw]} /* {fw}.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = {fw}.framework; path = System/Library/Frameworks/{fw}.framework; sourceTree = SDKROOT; }};')
lines.append(f'\t\t{product_ref} /* AzureQL.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = AzureQL.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
lines.append("/* End PBXFileReference section */")
lines.append("")

# PBXFrameworksBuildPhase
lines.append("/* Begin PBXFrameworksBuildPhase section */")
lines.append(f"\t\t{frameworks_phase} /* Frameworks */ = {{")
lines.append("\t\t\tisa = PBXFrameworksBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for fw in frameworks:
    lines.append(f"\t\t\t\t{fw_builds[fw]} /* {fw}.framework in Frameworks */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXFrameworksBuildPhase section */")
lines.append("")

# PBXGroup — build a nested group tree from paths
lines.append("/* Begin PBXGroup section */")

# Collect directories
dirs = set()
for rel in swift_files + resources:
    d = os.path.dirname(rel)
    while d and d != ".":
        dirs.add(d)
        d = os.path.dirname(d)
dir_ids = {d: uid("dir:" + d) for d in dirs}

def children_of(parent):
    kids = []
    for d in sorted(dirs):
        if os.path.dirname(d) == parent:
            kids.append((dir_ids[d], os.path.basename(d)))
    for rel in swift_files + resources:
        if os.path.dirname(rel) == parent:
            kids.append((file_refs[rel], os.path.basename(rel)))
    return kids

# Main group
lines.append(f"\t\t{main_group} = {{")
lines.append("\t\t\tisa = PBXGroup;")
lines.append("\t\t\tchildren = (")
lines.append(f"\t\t\t\t{dir_ids['AzureQL']} /* AzureQL */,")
lines.append(f"\t\t\t\t{products_group} /* Products */,")
lines.append("\t\t\t);")
lines.append("\t\t\tsourceTree = \"<group>\";")
lines.append("\t\t};")

for d in sorted(dirs):
    lines.append(f"\t\t{dir_ids[d]} /* {os.path.basename(d)} */ = {{")
    lines.append("\t\t\tisa = PBXGroup;")
    lines.append("\t\t\tchildren = (")
    for cid, cname in children_of(d):
        lines.append(f"\t\t\t\t{cid} /* {cname} */,")
    lines.append("\t\t\t);")
    lines.append(f"\t\t\tpath = {os.path.basename(d)};")
    lines.append("\t\t\tsourceTree = \"<group>\";")
    lines.append("\t\t};")

lines.append(f"\t\t{products_group} /* Products */ = {{")
lines.append("\t\t\tisa = PBXGroup;")
lines.append("\t\t\tchildren = (")
lines.append(f"\t\t\t\t{product_ref} /* AzureQL.app */,")
lines.append("\t\t\t);")
lines.append("\t\t\tname = Products;")
lines.append("\t\t\tsourceTree = \"<group>\";")
lines.append("\t\t};")
lines.append("/* End PBXGroup section */")
lines.append("")

# PBXNativeTarget
lines.append("/* Begin PBXNativeTarget section */")
lines.append(f"\t\t{target_id} /* AzureQL */ = {{")
lines.append("\t\t\tisa = PBXNativeTarget;")
lines.append(f"\t\t\tbuildConfigurationList = {target_config_list} /* Build configuration list for PBXNativeTarget \"AzureQL\" */;")
lines.append("\t\t\tbuildPhases = (")
lines.append(f"\t\t\t\t{sources_phase} /* Sources */,")
lines.append(f"\t\t\t\t{frameworks_phase} /* Frameworks */,")
lines.append(f"\t\t\t\t{resources_phase} /* Resources */,")
lines.append("\t\t\t);")
lines.append("\t\t\tbuildRules = (")
lines.append("\t\t\t);")
lines.append("\t\t\tdependencies = (")
lines.append("\t\t\t);")
lines.append("\t\t\tname = AzureQL;")
lines.append("\t\t\tproductName = AzureQL;")
lines.append(f"\t\t\tproductReference = {product_ref} /* AzureQL.app */;")
lines.append("\t\t\tproductType = \"com.apple.product-type.application\";")
lines.append("\t\t};")
lines.append("/* End PBXNativeTarget section */")
lines.append("")

# PBXProject
lines.append("/* Begin PBXProject section */")
lines.append(f"\t\t{proj_id} /* Project object */ = {{")
lines.append("\t\t\tisa = PBXProject;")
lines.append("\t\t\tattributes = {")
lines.append("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
lines.append("\t\t\t\tLastSwiftUpdateCheck = 1500;")
lines.append("\t\t\t\tLastUpgradeCheck = 1500;")
lines.append("\t\t\t\tTargetAttributes = {")
lines.append(f"\t\t\t\t\t{target_id} = {{")
lines.append("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;")
lines.append("\t\t\t\t\t};")
lines.append("\t\t\t\t};")
lines.append("\t\t\t};")
lines.append(f"\t\t\tbuildConfigurationList = {proj_config_list} /* Build configuration list for PBXProject \"AzureQL\" */;")
lines.append("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
lines.append("\t\t\tdevelopmentRegion = en;")
lines.append("\t\t\thasScannedForEncodings = 0;")
lines.append("\t\t\tknownRegions = (")
lines.append("\t\t\t\ten,")
lines.append("\t\t\t\tBase,")
lines.append("\t\t\t);")
lines.append(f"\t\t\tmainGroup = {main_group};")
lines.append(f"\t\t\tproductRefGroup = {products_group} /* Products */;")
lines.append("\t\t\tprojectDirPath = \"\";")
lines.append("\t\t\tprojectRoot = \"\";")
lines.append("\t\t\ttargets = (")
lines.append(f"\t\t\t\t{target_id} /* AzureQL */,")
lines.append("\t\t\t);")
lines.append("\t\t};")
lines.append("/* End PBXProject section */")
lines.append("")

# PBXResourcesBuildPhase
lines.append("/* Begin PBXResourcesBuildPhase section */")
lines.append(f"\t\t{resources_phase} /* Resources */ = {{")
lines.append("\t\t\tisa = PBXResourcesBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for rel in resources:
    lines.append(f"\t\t\t\t{build_files[rel]} /* {os.path.basename(rel)} in Resources */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXResourcesBuildPhase section */")
lines.append("")

# PBXSourcesBuildPhase
lines.append("/* Begin PBXSourcesBuildPhase section */")
lines.append(f"\t\t{sources_phase} /* Sources */ = {{")
lines.append("\t\t\tisa = PBXSourcesBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for rel in swift_files:
    lines.append(f"\t\t\t\t{build_files[rel]} /* {os.path.basename(rel)} in Sources */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXSourcesBuildPhase section */")
lines.append("")

# XCBuildConfiguration
lines.append("/* Begin XCBuildConfiguration section */")

def config_block(cid, name, settings):
    out = [f"\t\t{cid} /* {name} */ = {{", "\t\t\tisa = XCBuildConfiguration;", "\t\t\tbuildSettings = {"]
    for k, v in settings.items():
        out.append(f"\t\t\t\t{k} = {v};")
    out.append("\t\t\t};")
    out.append(f"\t\t\tname = {name};")
    out.append("\t\t};")
    return out

proj_settings = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_ANALYZER_NONNULL": "YES",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "NO",
    "DEBUG_INFORMATION_FORMAT": '"dwarf-with-dsym"',
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "IPHONEOS_DEPLOYMENT_TARGET": "16.0",
    "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
    "MTL_ENABLE_DEBUG_INFO": "NO",
    "SDKROOT": "iphoneos",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": '"1,2"',
}

target_settings = {
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "CODE_SIGNING_ALLOWED": "NO",
    "CODE_SIGNING_REQUIRED": "NO",
    "CURRENT_PROJECT_VERSION": "1",
    "GENERATE_INFOPLIST_FILE": "NO",
    "INFOPLIST_FILE": "AzureQL/Info.plist",
    "LD_RUNPATH_SEARCH_PATHS": '"$(inherited) @executable_path/Frameworks"',
    "MARKETING_VERSION": "1.0.0",
    "PRODUCT_BUNDLE_IDENTIFIER": "com.corenano.azureql",
    "PRODUCT_NAME": '"$(TARGET_NAME)"',
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": '"1,2"',
}

lines += config_block(proj_debug, "Debug", proj_settings)
lines += config_block(proj_release, "Release", proj_settings)
lines += config_block(target_debug, "Debug", target_settings)
lines += config_block(target_release, "Release", target_settings)
lines.append("/* End XCBuildConfiguration section */")
lines.append("")

# XCConfigurationList
lines.append("/* Begin XCConfigurationList section */")
lines.append(f"\t\t{proj_config_list} /* Build configuration list for PBXProject \"AzureQL\" */ = {{")
lines.append("\t\t\tisa = XCConfigurationList;")
lines.append("\t\t\tbuildConfigurations = (")
lines.append(f"\t\t\t\t{proj_debug} /* Debug */,")
lines.append(f"\t\t\t\t{proj_release} /* Release */,")
lines.append("\t\t\t);")
lines.append("\t\t\tdefaultConfigurationIsVisible = 0;")
lines.append("\t\t\tdefaultConfigurationName = Release;")
lines.append("\t\t};")
lines.append(f"\t\t{target_config_list} /* Build configuration list for PBXNativeTarget \"AzureQL\" */ = {{")
lines.append("\t\t\tisa = XCConfigurationList;")
lines.append("\t\t\tbuildConfigurations = (")
lines.append(f"\t\t\t\t{target_debug} /* Debug */,")
lines.append(f"\t\t\t\t{target_release} /* Release */,")
lines.append("\t\t\t);")
lines.append("\t\t\tdefaultConfigurationIsVisible = 0;")
lines.append("\t\t\tdefaultConfigurationName = Release;")
lines.append("\t\t};")
lines.append("/* End XCConfigurationList section */")
lines.append("\t};")
lines.append(f"\trootObject = {proj_id} /* Project object */;")
lines.append("}")

out_dir = os.path.join(ROOT, "AzureQL.xcodeproj")
os.makedirs(out_dir, exist_ok=True)
with open(os.path.join(out_dir, "project.pbxproj"), "w") as f:
    f.write("\n".join(lines) + "\n")
print(f"wrote project.pbxproj with {len(swift_files)} swift files")
