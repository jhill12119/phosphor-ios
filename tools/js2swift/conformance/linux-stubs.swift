// Linux only (local conformance builds): the Metal engine is Apple-only; the host only tells it what geometry is dropped.
#if !canImport(Metal)
final class PHMetal { func drop(_ geo: JS) {} }
#endif
