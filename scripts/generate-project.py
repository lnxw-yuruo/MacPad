#!/usr/bin/env python3
"""Regenerate Xcode targets and native syntax build integration."""
from pathlib import Path
import hashlib

root = Path(__file__).resolve().parents[1]
objects = {}
def identifier(name):
    return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def add(name, value):
    key = identifier(name)
    objects[key] = value
    return key
def quote(value):
    return '"' + str(value).replace('\\', '\\\\').replace('"', '\\"') + '"'
def array(values):
    return '(' + ', '.join(values) + ')'
def config_list(name, settings):
    configs = []
    for mode in ['Debug', 'Release', 'MAS']:
        values = dict(settings)
        values['SWIFT_OPTIMIZATION_LEVEL'] = '-Onone' if mode == 'Debug' else '-O'
        values['DEBUG_INFORMATION_FORMAT'] = 'dwarf' if mode == 'Debug' else 'dwarf-with-dsym'
        if mode == 'Debug':
            values['ENABLE_TESTABILITY'] = 'YES'
            values['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'DEBUG'
        if mode == 'MAS':
            values['CODE_SIGN_STYLE'] = 'Automatic'
            values['CODE_SIGN_IDENTITY'] = 'Apple Development'
            values['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = ['$(inherited)', 'MACPAD_APP_STORE']
            # Supply DEVELOPMENT_TEAM and product IDs through local Xcode settings
            # or xcodebuild overrides; never store an account's private team here.
            if name == 'MacPad':
                values['ENABLE_APP_SANDBOX'] = 'YES'
                values['CODE_SIGN_ENTITLEMENTS'] = 'MacPad/MacPad.entitlements'
                values['MACPAD_PRIVACY_POLICY_URL'] = ''
                values['MACPAD_DISTRIBUTION_CHANNEL'] = 'app-store'
        body = ' '.join(key + ' = ' + (array(quote(item) for item in value) if isinstance(value, list) else quote(value)) + ';' for key, value in values.items())
        configs.append(add(name + mode, f'{{isa = XCBuildConfiguration; name = {mode}; buildSettings = {{{body}}};}}'))
    return add(name + 'Configurations', '{isa = XCConfigurationList; buildConfigurations = ' + array(configs) + '; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}')

products = []
groups = []
targets = []
app_id = identifier('target MacPad')
for name, paths, product_type in [
    ('MacPad', sorted(root.glob('MacPad/**/*.swift')), 'com.apple.product-type.application'),
    ('MacPadTests', [root / 'MacPadTests' / file for file in ['CoreAssertions.swift', 'CoreTests.swift', 'EditorContractTests.swift']], 'com.apple.product-type.bundle.unit-test'),
    ('MacPadUITests', sorted(root.glob('MacPadUITests/*.swift')), 'com.apple.product-type.bundle.ui-testing')
]:
    refs = []
    builds = []
    for path in paths:
        rel = str(path.relative_to(root))
        ref = add('file ' + rel, '{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ' + quote(rel) + '; sourceTree = SOURCE_ROOT;}')
        refs.append(ref)
        builds.append(add('build ' + rel, '{isa = PBXBuildFile; fileRef = ' + ref + ';}'))
    groups.append(add('group ' + name, '{isa = PBXGroup; name = ' + quote(name) + '; children = ' + array(refs) + '; sourceTree = "<group>";}'))
    extension = 'app' if name == 'MacPad' else 'xctest'
    product = add('product ' + name, '{isa = PBXFileReference; explicitFileType = ' + ('wrapper.application' if extension == 'app' else 'wrapper.cfbundle') + '; path = ' + quote(name + '.' + extension) + '; sourceTree = BUILT_PRODUCTS_DIR;}')
    products.append(product)
    source = add('sources ' + name, '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ' + array(builds) + '; runOnlyForDeploymentPostprocessing = 0;}')
    framework = add('frameworks ' + name, '{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;}')
    settings = {'PRODUCT_NAME': '$(TARGET_NAME)', 'PRODUCT_BUNDLE_IDENTIFIER': 'local.macpad.' + name.lower(),
        'SWIFT_VERSION': '5.0', 'MACOSX_DEPLOYMENT_TARGET': '13.0', 'SDKROOT': 'macosx',
        'CODE_SIGN_IDENTITY': '-', 'CODE_SIGN_STYLE': 'Manual', 'COMBINE_HIDPI_IMAGES': 'YES',
        'GENERATE_INFOPLIST_FILE': 'YES', 'MACPAD_DISTRIBUTION_CHANNEL': 'development', 'ARCHS': '$(ARCHS_STANDARD)',
        'SWIFT_INCLUDE_PATHS': ['$(inherited)', '$(PROJECT_DIR)/Vendor/MacPadSyntax']}
    dependencies = []
    if name == 'MacPad':
        settings.update({'PRODUCT_BUNDLE_IDENTIFIER': 'local.macpad.editor', 'GENERATE_INFOPLIST_FILE': 'NO', 'INFOPLIST_FILE': 'MacPad/Resources/Info.plist', 'ENABLE_APP_SANDBOX': 'NO',
            'ENABLE_USER_SCRIPT_SANDBOXING': 'NO',
            'LIBRARY_SEARCH_PATHS': ['$(inherited)', '$(PROJECT_DIR)/.build/syntax-universal'],
            'OTHER_LDFLAGS': ['$(inherited)', '-lMacPadSyntax']})
    else:
        settings['TEST_TARGET_NAME'] = 'MacPad'
        if name == 'MacPadTests':
            settings['TEST_HOST'] = '$(BUILT_PRODUCTS_DIR)/MacPad.app/Contents/MacOS/MacPad'
            settings['BUNDLE_LOADER'] = '$(TEST_HOST)'
        proxy = add('proxy ' + name, '{isa = PBXContainerItemProxy; containerPortal = ' + identifier('project') + '; proxyType = 1; remoteGlobalIDString = ' + app_id + '; remoteInfo = MacPad;}')
        dependencies.append(add('dependency ' + name, '{isa = PBXTargetDependency; target = ' + app_id + '; targetProxy = ' + proxy + ';}'))
    phases = [source, framework]
    if name == 'MacPad':
        native_script = """set -euo pipefail
cd "$PROJECT_DIR"
bash scripts/build-syntax.sh arm64
bash scripts/build-syntax.sh x86_64
mkdir -p .build/syntax-universal
xcrun lipo -create .build/syntax-arm64/libMacPadSyntax.a .build/syntax-x86_64/libMacPadSyntax.a -output .build/syntax-universal/libMacPadSyntax.a
python3 scripts/prepare-notices.py
"""
        native_phase = add('native syntax phase', '{isa = PBXShellScriptBuildPhase; name = "Build Native Syntax"; buildActionMask = 2147483647; files = (); inputPaths = (); outputPaths = (); alwaysOutOfDate = 1; runOnlyForDeploymentPostprocessing = 0; shellPath = /bin/bash; shellScript = ' + quote(native_script).replace('\n', '\\n') + ';}')
        phases.insert(0, native_phase)
        icon_ref = add('icon file', '{isa = PBXFileReference; lastKnownFileType = image.icns; path = "MacPad/Resources/AppIcon.icns"; sourceTree = SOURCE_ROOT;}')
        icon_build = add('icon build', '{isa = PBXBuildFile; fileRef = ' + icon_ref + ';}')
        manifest = add('privacy manifest', '{isa = PBXFileReference; lastKnownFileType = text.xml; path = "MacPad/Resources/PrivacyInfo.xcprivacy"; sourceTree = SOURCE_ROOT;}')
        manifest_build = add('privacy manifest build', '{isa = PBXBuildFile; fileRef = ' + manifest + ';}')
        groups.append(add('resources group', '{isa = PBXGroup; name = Resources; children = (' + icon_ref + ', ' + manifest + '); sourceTree = "<group>";}'))
        localization_builds = [icon_build, manifest_build]
        for language in ['en', 'zh-Hans', 'ja', 'de']:
            resource_path = 'MacPad/Resources/' + language + '.lproj'
            resource = add('locale ' + language, '{isa = PBXFileReference; lastKnownFileType = folder; path = ' + quote(resource_path) + '; sourceTree = SOURCE_ROOT;}')
            localization_builds.append(add('locale build ' + language, '{isa = PBXBuildFile; fileRef = ' + resource + ';}'))
        notices = add('native notices', '{isa = PBXFileReference; lastKnownFileType = folder; path = "MacPad/Resources/ThirdPartyNotices"; sourceTree = SOURCE_ROOT;}')
        localization_builds.append(add('native notices build', '{isa = PBXBuildFile; fileRef = ' + notices + ';}'))
        phases.append(add('resources phase', '{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ' + array(localization_builds) + '; runOnlyForDeploymentPostprocessing = 0;}'))
    configs = config_list(name, settings)
    targets.append(add('target ' + name, '{isa = PBXNativeTarget; name = ' + name + '; productName = ' + name + '; productReference = ' + product + '; productType = ' + quote(product_type) + '; buildConfigurationList = ' + configs + '; buildPhases = ' + array(phases) + '; buildRules = (); dependencies = ' + array(dependencies) + ';}'))
products_group = add('products', '{isa = PBXGroup; name = Products; children = ' + array(products) + '; sourceTree = "<group>";}')
main_group = add('main', '{isa = PBXGroup; children = ' + array(groups + [products_group]) + '; sourceTree = "<group>";}')
configs = config_list('project', {'CLANG_ENABLE_MODULES': 'YES', 'SWIFT_VERSION': '5.0', 'MACOSX_DEPLOYMENT_TARGET': '13.0'})
project = add('project', '{isa = PBXProject; attributes = {LastUpgradeCheck = 1600; BuildIndependentTargetsInParallel = YES;}; buildConfigurationList = ' + configs + '; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base, "zh-Hans", ja, de); mainGroup = ' + main_group + '; productRefGroup = ' + products_group + '; projectDirPath = ""; projectRoot = ""; targets = ' + array(targets) + ';}')
(root / 'MacPad.xcodeproj' / 'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n' + '\n'.join(key + ' = ' + body + ';' for key, body in objects.items()) + '\n}; rootObject = ' + project + ';}\n')

def reference(name):
    extension = 'app' if name == 'MacPad' else 'xctest'
    return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{identifier("target " + name)}" BuildableName="{name}.{extension}" BlueprintName="{name}" ReferencedContainer="container:MacPad.xcodeproj"/>'
(root / 'MacPad.xcodeproj/xcshareddata/xcschemes/MacPad.xcscheme').write_text('''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">''' + reference('MacPad') + '''</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><EnvironmentVariables><EnvironmentVariable key="MACPAD_TEST_MODE" value="1" isEnabled="YES"/></EnvironmentVariables><Testables>''' + ''.join('<TestableReference skipped="NO">' + reference(name) + '</TestableReference>' for name in ['MacPadTests', 'MacPadUITests']) + '''</Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">''' + reference('MacPad') + '''</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">''' + reference('MacPad') + '''</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/>
<ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''')
# Preserve the normal development scheme, and give App Store runs/archives
# matching MAS configurations across the project and all targets.
scheme_path = root / 'MacPad.xcodeproj/xcshareddata/xcschemes/MacPad.xcscheme'
mas_scheme = scheme_path.read_text()
for action, configuration in [('LaunchAction', 'Debug'), ('ProfileAction', 'Release'), ('ArchiveAction', 'Release')]:
    mas_scheme = mas_scheme.replace(f'<{action} buildConfiguration="{configuration}"', f'<{action} buildConfiguration="MAS"')
(root / 'MacPad.xcodeproj/xcshareddata/xcschemes/MacPad-MAS.xcscheme').write_text(mas_scheme)
print('Generated MacPad.xcodeproj')
