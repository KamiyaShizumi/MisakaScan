.assembly extern mscorlib {}
.assembly EpPng { .hash algorithm 0x00008004 }
.module EpPng.dll
.file PngScan.netmodule .hash = ( @MODULE_HASH@ )
.module extern PngScan.netmodule
.class extern public PngScanPlugin { .file PngScan.netmodule }
.corflags 0x00000002

// Epson discovers this x86 cdecl export via GetProcAddress.
.vtfixup [1] int32 fromunmanaged at EntrySlot
.data EntrySlot = int32(0)
.method public static int32 modopt([mscorlib]System.Runtime.CompilerServices.CallConvCdecl)
    EPScanEntry(int32 operation, native int context, native int argument) cil managed
{
    .vtentry 1 : 1
    .export [1] as EPScanEntry
    .maxstack 3
    ldarg.0
    ldarg.1
    ldarg.2
    call int32 [.module PngScan.netmodule]PngScanPlugin::Dispatch(int32, native int, native int)
    ret
}
