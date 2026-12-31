import Darwin
import ObjectiveC
import XCTest

private struct LHFunctionHookC {
    var function: UnsafeMutableRawPointer?
    var replacement: UnsafeMutableRawPointer?
    var oldptr: UnsafeMutableRawPointer?
    var options: UnsafeMutableRawPointer?
}

private struct LHMemoryPatchC {
    var destination: UnsafeMutableRawPointer?
    var data: UnsafeRawPointer?
    var size: Int
    var options: UnsafeMutableRawPointer?
}

private struct SubstituteFunctionHookC {
    var function: UnsafeMutableRawPointer?
    var replacement: UnsafeMutableRawPointer?
    var oldPtr: UnsafeMutableRawPointer?
    var options: Int32
}

private struct SubstituteImportHookC {
    var name: UnsafePointer<CChar>?
    var replacement: UnsafeMutableRawPointer?
    var oldPtr: UnsafeMutableRawPointer?
    var options: Int32
}

@_silgen_name("MSHookMessageEx")
private func shimMSHookMessageEx(_ cls: AnyClass?, _ selector: Selector, _ hook: IMP, _ old: UnsafeMutablePointer<IMP?>?)

@_silgen_name("MSHookClassPair")
private func shimMSHookClassPair(_ cls: AnyClass?, _ hook: AnyClass?, _ old: AnyClass?)

@_silgen_name("MSGetImageByName")
private func shimMSGetImageByName(_ file: UnsafePointer<CChar>?) -> UnsafeRawPointer?

@_silgen_name("MSCloseImage")
private func shimMSCloseImage(_ image: UnsafeRawPointer?)

@_silgen_name("MSFindSymbol")
private func shimMSFindSymbol(_ image: UnsafeRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?

@_silgen_name("MSHookFunction")
private func shimMSHookFunction(
    _ symbol: UnsafeMutableRawPointer?,
    _ replace: UnsafeMutableRawPointer?,
    _ result: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
)

@_silgen_name("MSHookMemory")
private func shimMSHookMemory(_ target: UnsafeMutableRawPointer?, _ data: UnsafeRawPointer?, _ size: Int)

@_silgen_name("LBHookMessage")
private func shimLBHookMessage(
    _ cls: AnyClass?,
    _ selector: Selector,
    _ replacement: UnsafeMutableRawPointer?,
    _ oldPtr: UnsafeMutableRawPointer?
) -> Int32

@_silgen_name("LHOpenImage")
private func shimLHOpenImage(_ path: UnsafePointer<CChar>?) -> UnsafeRawPointer?

@_silgen_name("LHCloseImage")
private func shimLHCloseImage(_ lib: UnsafeRawPointer?)

@_silgen_name("LHFindSymbols")
private func shimLHFindSymbols(
    _ lib: UnsafeRawPointer?,
    _ search: UnsafeMutablePointer<UnsafePointer<CChar>?>?,
    _ searchSyms: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
    _ searchSymCount: Int
) -> Bool

@_silgen_name("LHHookFunctions")
private func shimLHHookFunctions(_ hooks: UnsafePointer<LHFunctionHookC>?, _ count: Int32) -> Int32

@_silgen_name("LHPatchMemory")
private func shimLHPatchMemory(_ patches: UnsafePointer<LHMemoryPatchC>?, _ count: Int32) -> Int32

@_silgen_name("substitute_hook_objc_message")
private func shimSubstituteHookObjCMessage(
    _ cls: AnyClass?,
    _ selector: Selector,
    _ replacement: UnsafeMutableRawPointer?,
    _ oldPtr: UnsafeMutableRawPointer?,
    _ createdIMPPtr: UnsafeMutablePointer<Bool>?
) -> Int32

@_silgen_name("substitute_open_image")
private func shimSubstituteOpenImage(_ filename: UnsafePointer<CChar>?) -> OpaquePointer?

@_silgen_name("substitute_close_image")
private func shimSubstituteCloseImage(_ handle: OpaquePointer?)

@_silgen_name("substitute_find_private_syms")
private func shimSubstituteFindPrivateSyms(
    _ handle: OpaquePointer?,
    _ names: UnsafeMutablePointer<UnsafePointer<CChar>?>?,
    _ syms: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
    _ nsyms: Int
) -> Int32

@_silgen_name("substitute_hook_functions")
private func shimSubstituteHookFunctions(
    _ hooks: UnsafePointer<SubstituteFunctionHookC>?,
    _ nhooks: Int,
    _ recordp: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
    _ options: Int32
) -> Int32

@_silgen_name("substitute_interpose_imports")
private func shimSubstituteInterposeImports(
    _ hooks: UnsafePointer<SubstituteImportHookC>?,
    _ nhooks: Int,
    _ recordp: UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
    _ options: Int32
) -> Int32

@_silgen_name("substitute_free_created_imp")
private func shimSubstituteFreeCreatedIMP(_ imp: IMP?)

@_cdecl("signa_substrate_test_probe")
public func signaSubstrateTestProbe() -> Int32 { 42 }

private class ShimBaseTarget: NSObject {
    @objc dynamic func greeting() -> NSString { "base" }
}

private class ShimSubTarget: ShimBaseTarget {}

private class ShimLBTarget: NSObject {
    @objc dynamic func label() -> NSString { "lb-orig" }
}

private class ShimSubstituteTarget: NSObject {
    @objc dynamic func subValue() -> NSString { "sub-orig" }
}

private class ShimPairTarget: NSObject {
    @objc dynamic func instanceValue() -> Int32 { 10 }
    @objc dynamic class func classValue() -> Int32 { 20 }
}

private class ShimPairHook: NSObject {
    @objc dynamic func instanceValue() -> Int32 { 110 }
    @objc dynamic class func classValue() -> Int32 { 220 }
}

private class ShimPairOld: NSObject {}

private var storedSubOrigIMP: IMP?
private var storedLBOrigIMP: IMP?
private var storedSubstituteOrigIMP: IMP?

private let subReplacementBlock: @convention(block) (AnyObject) -> NSString = { target in
    let origFn = unsafeBitCast(storedSubOrigIMP, to: (@convention(c) (AnyObject, Selector) -> NSString).self)
    let orig = origFn(target, #selector(ShimBaseTarget.greeting))
    return "hooked(\(orig))" as NSString
}

private let lbReplacementBlock: @convention(block) (AnyObject) -> NSString = { target in
    let origFn = unsafeBitCast(storedLBOrigIMP, to: (@convention(c) (AnyObject, Selector) -> NSString).self)
    let orig = origFn(target, #selector(ShimLBTarget.label))
    return "lb(\(orig))" as NSString
}

private let substituteReplacementBlock: @convention(block) (AnyObject) -> NSString = { target in
    let origFn = unsafeBitCast(storedSubstituteOrigIMP, to: (@convention(c) (AnyObject, Selector) -> NSString).self)
    let orig = origFn(target, #selector(ShimSubstituteTarget.subValue))
    return "sub(\(orig))" as NSString
}

private func fakeReplacementFn() -> Int32 { 999 }

final class SignaSubstrateShimTests: XCTestCase {
    func testMSHookMessageExPreservesSuperclassMethodWhenHookingSubclass() {
        let sel = #selector(ShimBaseTarget.greeting)
        let hookIMP = imp_implementationWithBlock(subReplacementBlock)
        defer { imp_removeBlock(hookIMP) }

        storedSubOrigIMP = nil
        shimMSHookMessageEx(ShimSubTarget.self, sel, hookIMP, &storedSubOrigIMP)
        XCTAssertNotNil(storedSubOrigIMP)

        // Subclass receives hook and calls original superclass implementation.
        XCTAssertEqual(ShimSubTarget().greeting(), "hooked(base)")
        // Superclass must remain untouched.
        XCTAssertEqual(ShimBaseTarget().greeting(), "base")
    }

    func testLBHookMessageAndSubstituteHookObjCMessage() {
        let lbSel = #selector(ShimLBTarget.label)
        let lbIMP = imp_implementationWithBlock(lbReplacementBlock)
        defer { imp_removeBlock(lbIMP) }
        storedLBOrigIMP = nil
        let lbRC = shimLBHookMessage(
            ShimLBTarget.self,
            lbSel,
            UnsafeMutableRawPointer(lbIMP),
            &storedLBOrigIMP
        )
        XCTAssertEqual(lbRC, 0)
        XCTAssertNotNil(storedLBOrigIMP)
        XCTAssertEqual(ShimLBTarget().label(), "lb(lb-orig)")

        let subSel = #selector(ShimSubstituteTarget.subValue)
        let subIMP = imp_implementationWithBlock(substituteReplacementBlock)
        defer { imp_removeBlock(subIMP) }
        storedSubstituteOrigIMP = nil
        var createdIMP = true
        let subRC = shimSubstituteHookObjCMessage(
            ShimSubstituteTarget.self,
            subSel,
            UnsafeMutableRawPointer(subIMP),
            &storedSubstituteOrigIMP,
            &createdIMP
        )
        XCTAssertEqual(subRC, 0)
        XCTAssertFalse(createdIMP)
        XCTAssertNotNil(storedSubstituteOrigIMP)
        XCTAssertEqual(ShimSubstituteTarget().subValue(), "sub(sub-orig)")
        shimSubstituteFreeCreatedIMP(nil)
    }

    func testMSHookClassPairHooksInstanceAndClassMethods() {
        shimMSHookClassPair(ShimPairTarget.self, ShimPairHook.self, ShimPairOld.self)
        XCTAssertEqual(ShimPairTarget().instanceValue(), 110)
        XCTAssertEqual(ShimPairTarget.classValue(), 220)

        let oldInstance = class_getInstanceMethod(ShimPairOld.self, #selector(ShimPairTarget.instanceValue))
        XCTAssertNotNil(oldInstance)
        if let oldInstance {
            let fn = unsafeBitCast(method_getImplementation(oldInstance), to: (@convention(c) (AnyObject, Selector) -> Int32).self)
            XCTAssertEqual(fn(ShimPairOld(), #selector(ShimPairTarget.instanceValue)), 10)
        }
        let oldClass = class_getClassMethod(ShimPairOld.self, #selector(ShimPairTarget.classValue))
        XCTAssertNotNil(oldClass)
        if let oldClass {
            let fn = unsafeBitCast(method_getImplementation(oldClass), to: (@convention(c) (AnyClass, Selector) -> Int32).self)
            XCTAssertEqual(fn(ShimPairOld.self, #selector(ShimPairTarget.classValue)), 20)
        }
    }

    func testImageAndSymbolResolutionAPIs() {
        let globalSym = shimMSFindSymbol(nil, "_getpid")
        XCTAssertNotNil(globalSym)
        let missingSym = shimMSFindSymbol(nil, "_definitely_nonexistent_signa_symbol_12345")
        XCTAssertNil(missingSym)

        let image = shimMSGetImageByName("SignaAppTests")
        XCTAssertNotNil(image)
        let probePtr = shimMSFindSymbol(image, "signa_substrate_test_probe")
        XCTAssertNotNil(probePtr)
        shimMSCloseImage(image)

        let lhImage = shimLHOpenImage("SignaAppTests")
        XCTAssertNotNil(lhImage)
        var names: [UnsafePointer<CChar>?] = [strdup("signa_substrate_test_probe").map { UnsafePointer($0) }]
        defer { names.forEach { if let p = $0 { free(UnsafeMutableRawPointer(mutating: p)) } } }
        var syms: [UnsafeMutableRawPointer?] = [nil]
        let allFound = shimLHFindSymbols(lhImage, &names, &syms, 1)
        XCTAssertTrue(allFound)
        XCTAssertNotNil(syms[0])
        shimLHCloseImage(lhImage)

        let subHandle = shimSubstituteOpenImage("SignaAppTests")
        XCTAssertNotNil(subHandle)
        var subSyms: [UnsafeMutableRawPointer?] = [nil]
        let subRC = shimSubstituteFindPrivateSyms(subHandle, &names, &subSyms, 1)
        XCTAssertEqual(subRC, 0)
        XCTAssertNotNil(subSyms[0])
        shimSubstituteCloseImage(subHandle)
    }

    func testFunctionHooksAndJailedMemoryNoOpsAreSafe() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let targetSym = dlsym(rtldDefault, "signa_substrate_test_probe") else {
            return XCTFail("Expected signa_substrate_test_probe symbol to be resolvable")
        }
        let replacement = unsafeBitCast(fakeReplacementFn as @convention(c) () -> Int32, to: UnsafeMutableRawPointer.self)

        var msOld: UnsafeMutableRawPointer?
        shimMSHookFunction(targetSym, replacement, &msOld)
        XCTAssertNotNil(msOld)

        var lhOld: UnsafeMutableRawPointer?
        let lhHook = withUnsafeMutablePointer(to: &lhOld) { ptr in
            LHFunctionHookC(function: targetSym, replacement: replacement, oldptr: ptr, options: nil)
        }
        XCTAssertEqual(withUnsafePointer(to: lhHook) { shimLHHookFunctions($0, 1) }, 1)
        XCTAssertNotNil(lhOld)

        var subOld: UnsafeMutableRawPointer?
        var record: UnsafeMutableRawPointer?
        let subHook = withUnsafeMutablePointer(to: &subOld) { ptr in
            SubstituteFunctionHookC(function: targetSym, replacement: replacement, oldPtr: ptr, options: 0)
        }
        XCTAssertEqual(withUnsafePointer(to: subHook) { shimSubstituteHookFunctions($0, 1, &record, 0) }, 0)
        XCTAssertNotNil(subOld)

        var importOld: UnsafeMutableRawPointer?
        let name = strdup("signa_nonexistent_import_target")
        defer { free(name) }
        let importHook = withUnsafeMutablePointer(to: &importOld) { ptr in
            SubstituteImportHookC(name: name, replacement: replacement, oldPtr: ptr, options: 0)
        }
        XCTAssertEqual(withUnsafePointer(to: importHook) { shimSubstituteInterposeImports($0, 1, &record, 0) }, 0)

        var dummy: UInt32 = 0x1234_5678
        var patchBytes: UInt32 = 0xDEAD_BEEF
        withUnsafeMutablePointer(to: &dummy) { dst in
            withUnsafePointer(to: &patchBytes) { src in
                shimMSHookMemory(dst, src, MemoryLayout<UInt32>.size)
                var patch = LHMemoryPatchC(destination: dst, data: src, size: MemoryLayout<UInt32>.size, options: nil)
                XCTAssertEqual(shimLHPatchMemory(&patch, 1), 0)
            }
        }
        XCTAssertEqual(dummy, 0x1234_5678)
    }
}
