import Cocoa
import FlutterMacOS
import PDFKit
import WebKit

// MARK: - Plugin entry point

public class FlutterNativeHtmlToPdfPlugin: NSObject, FlutterPlugin {

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "flutter_native_html_to_pdf",
            binaryMessenger: registrar.messenger
        )
        let instance = FlutterNativeHtmlToPdfPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {

        case "convertHtmlToPdf":
            guard let args = call.arguments as? [String: Any],
                  let html = args["html"] as? String,
                  let targetDirectory = args["targetDirectory"] as? String,
                  let targetName = args["targetName"] as? String
            else {
                result(FlutterError(
                    code: "INVALID_ARGUMENTS",
                    message: "Missing required arguments: html, targetDirectory, targetName",
                    details: nil
                ))
                return
            }
            let pageWidth  = args["pageWidth"]  as? Double
            let pageHeight = args["pageHeight"] as? Double

            MacHtmlToPdfConverter.convert(
                html: html,
                pageWidth: pageWidth,
                pageHeight: pageHeight
            ) { data, error in
                if let error = error {
                    result(error)
                    return
                }
                guard let data = data else {
                    result(FlutterError(code: "PDF_ERROR", message: "Failed to generate PDF data", details: nil))
                    return
                }
                do {
                    let dirURL = URL(fileURLWithPath: targetDirectory)
                    try FileManager.default.createDirectory(
                        at: dirURL,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                    let fileURL = dirURL.appendingPathComponent("\(targetName).pdf")
                    try data.write(to: fileURL)
                    result(fileURL.path)
                } catch {
                    result(FlutterError(code: "FILE_ERROR", message: error.localizedDescription, details: nil))
                }
            }

        case "convertHtmlToPdfBytes":
            guard let args = call.arguments as? [String: Any],
                  let html = args["html"] as? String
            else {
                result(FlutterError(
                    code: "INVALID_ARGUMENTS",
                    message: "Missing required argument: html",
                    details: nil
                ))
                return
            }
            let pageWidth  = args["pageWidth"]  as? Double
            let pageHeight = args["pageHeight"] as? Double

            MacHtmlToPdfConverter.convert(
                html: html,
                pageWidth: pageWidth,
                pageHeight: pageHeight
            ) { data, error in
                if let error = error {
                    result(error)
                    return
                }
                guard let data = data else {
                    result(FlutterError(code: "PDF_ERROR", message: "Failed to generate PDF data", details: nil))
                    return
                }
                result(FlutterStandardTypedData(bytes: data))
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }
}

// MARK: - Serial print operation queue
// AppKit's NSPrintOperation uses a shared main-thread current operation state,
// so running multiple NSPrintOperations concurrently can collide. Multiple
// WKWebViews load HTML concurrently, while only the final print step is
// serialized here.

private final class MacPrintQueue {
    static let shared = MacPrintQueue()

    private var isPrinting = false
    private var pending: [() -> Void] = []

    func enqueue(_ work: @escaping () -> Void) {
        if isPrinting {
            pending.append(work)
        } else {
            isPrinting = true
            work()
        }
    }

    func completeCurrent() {
        if pending.isEmpty {
            isPrinting = false
        } else {
            let next = pending.removeFirst()
            DispatchQueue.main.async {
                next()
            }
        }
    }
}

// MARK: - MacHtmlToPdfConverter

/// Loads HTML into an offscreen WKWebView attached to an invisible NSWindow,
/// then exports a paginated PDF via `WKWebView.printOperation(with:)`.
private class MacHtmlToPdfConverter: NSObject, WKNavigationDelegate {

    // Retain all in-flight converters until completion so ARC never drops them mid-flight.
    private static var instances = Set<MacHtmlToPdfConverter>()

    private let webView:       WKWebView
    private var hostWindow:    NSWindow?
    private let pdfPageWidth:  CGFloat
    private let pdfPageHeight: CGFloat
    private let completion:    (Data?, FlutterError?) -> Void
    private var completed = false
    private var tempPdfURL: URL?

    // Collected link annotations: one entry per visual rect of each <a href>.
    private var linkAnnotations: [(url: URL, pageIndex: Int, rectInPage: CGRect)] = []

    private init(
        pdfPageWidth:  CGFloat,
        pdfPageHeight: CGFloat,
        completion: @escaping (Data?, FlutterError?) -> Void
    ) {
        self.pdfPageWidth  = pdfPageWidth
        self.pdfPageHeight = pdfPageHeight
        self.completion    = completion

        // PDF points → CSS px:  px = pt × (96/72)
        let cssWidth  = pdfPageWidth  * 96.0 / 72.0
        let cssHeight = pdfPageHeight * 96.0 / 72.0

        let cfg = WKWebViewConfiguration()
        cfg.suppressesIncrementalRendering = true
        self.webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: cssWidth, height: cssHeight),
            configuration: cfg
        )

        super.init()
        self.webView.navigationDelegate = self

        // Attach to an offscreen invisible NSWindow so WebKit performs full layout
        // and NSPrintOperation can run without flashing or stealing window focus.
        let win = NSWindow(
            contentRect: NSRect(x: -100_000, y: -100_000, width: cssWidth, height: cssHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.contentView = self.webView
        self.hostWindow = win
    }

    static func convert(
        html:       String,
        pageWidth:  Double?,
        pageHeight: Double?,
        completion: @escaping (Data?, FlutterError?) -> Void
    ) {
        DispatchQueue.main.async {
            guard #available(macOS 11.0, *) else {
                completion(
                    nil,
                    FlutterError(
                        code: "UNSUPPORTED_OS",
                        message: "macOS 11.0 or later is required for HTML to PDF conversion.",
                        details: nil
                    )
                )
                return
            }

            let w = CGFloat(pageWidth  ?? 595.2)
            let h = CGFloat(pageHeight ?? 841.8)
            let conv = MacHtmlToPdfConverter(
                pdfPageWidth: w,
                pdfPageHeight: h,
                completion: completion
            )
            instances.insert(conv)
            conv.webView.loadHTMLString(Self.injectPrintColorAdjust(into: html), baseURL: nil)
        }
    }

    private static func injectPrintColorAdjust(into html: String) -> String {
        let style = "<style>* { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }</style>"
        if let range = html.range(of: "</head>", options: .caseInsensitive) {
            return html.replacingCharacters(in: range, with: style + "</head>")
        }
        if let range = html.range(of: "<head>", options: .caseInsensitive) {
            return html.replacingCharacters(in: range, with: "<head>" + style)
        }
        return style + html
    }

    // -------------------------------------------------------------------------
    // WKNavigationDelegate
    // -------------------------------------------------------------------------

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Wait for layout and query full rendered height.
        webView.evaluateJavaScript(
            "Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement ? document.documentElement.scrollHeight : 0)"
        ) { [weak self] value, _ in
            guard let self = self else { return }

            let cssWidth  = self.pdfPageWidth  * 96.0 / 72.0
            let cssHeight = self.pdfPageHeight * 96.0 / 72.0
            let jsHeight  = (value as? CGFloat) ?? cssHeight
            let newHeight = max(jsHeight, cssHeight)

            self.webView.frame = NSRect(x: 0, y: 0, width: cssWidth, height: newHeight)
            self.hostWindow?.setContentSize(NSSize(width: cssWidth, height: newHeight))

            // Give WebKit a short pass to settle layout and webfonts before exporting.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self else { return }
                self.extractLinks { [weak self] in
                    self?.enqueueExportPDF()
                }
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(nil, error: FlutterError(
            code: "LOAD_FAILED",
            message: error.localizedDescription,
            details: nil
        ))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(nil, error: FlutterError(
            code: "LOAD_FAILED",
            message: error.localizedDescription,
            details: nil
        ))
    }

    // -------------------------------------------------------------------------
    // Hyperlink extraction (mirrors iOS implementation)
    // -------------------------------------------------------------------------

    private func extractLinks(completion: @escaping () -> Void) {
        let js = """
        (function() {
            var scrollTop = window.pageYOffset
                || document.documentElement.scrollTop
                || (document.body ? document.body.scrollTop : 0)
                || 0;
            var links = [];
            var anchors = document.querySelectorAll('a[href]');
            for (var i = 0; i < anchors.length; i++) {
                var a = anchors[i];
                var href = a.href;
                if (!href || href.indexOf('javascript:') === 0) continue;
                var rects = Array.from(a.getClientRects());
                if (rects.length === 0) {
                    var br = a.getBoundingClientRect();
                    if (br.width > 0 && br.height > 0) rects = [br];
                }
                for (var j = 0; j < rects.length; j++) {
                    var r = rects[j];
                    if (r.width > 0 && r.height > 0) {
                        links.push({
                            href: href,
                            x: r.left,
                            y: r.top + scrollTop,
                            w: r.width,
                            h: r.height
                        });
                    }
                }
            }
            return JSON.stringify(links);
        })()
        """

        webView.evaluateJavaScript(js) { [weak self] value, _ in
            defer { completion() }
            guard let self = self,
                  let jsonString = value as? String,
                  let jsonData   = jsonString.data(using: .utf8),
                  let rawLinks   = try? JSONSerialization.jsonObject(with: jsonData)
                                       as? [[String: Any]]
            else { return }

            let scale: CGFloat = 72.0 / 96.0
            for link in rawLinks {
                guard let hrefStr = link["href"] as? String,
                      let url     = URL(string: hrefStr),
                      let xRaw    = link["x"] as? Double,
                      let yRaw    = link["y"] as? Double,
                      let wRaw    = link["w"] as? Double,
                      let hRaw    = link["h"] as? Double
                else { continue }

                let xPdf = CGFloat(xRaw) * scale
                let yPdf = CGFloat(yRaw) * scale
                let wPdf = CGFloat(wRaw) * scale
                let hPdf = CGFloat(hRaw) * scale

                let pageIndex = Int(yPdf / self.pdfPageHeight)
                let yOnPage   = yPdf - CGFloat(pageIndex) * self.pdfPageHeight
                let clampedH  = min(hPdf, self.pdfPageHeight - yOnPage)
                guard clampedH > 0 else { continue }

                let rectInPage = CGRect(x: xPdf, y: yOnPage, width: wPdf, height: clampedH)
                self.linkAnnotations.append(
                    (url: url, pageIndex: pageIndex, rectInPage: rectInPage)
                )
            }
        }
    }

    // -------------------------------------------------------------------------
    // PDF export via WKWebView.printOperation(with:) (macOS 11.0+)
    // -------------------------------------------------------------------------

    private func enqueueExportPDF() {
        MacPrintQueue.shared.enqueue { [weak self] in
            guard let self = self else {
                MacPrintQueue.shared.completeCurrent()
                return
            }
            self.runPrintOperation()
        }
    }

    private func runPrintOperation() {
        guard #available(macOS 11.0, *), let hostWindow = self.hostWindow else {
            MacPrintQueue.shared.completeCurrent()
            finish(nil, error: FlutterError(
                code: "PDF_ERROR",
                message: "Unable to initialize macOS print operation.",
                details: nil
            ))
            return
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("flutter_html_pdf_\(UUID().uuidString).pdf")
        self.tempPdfURL = tempURL

        let printInfo = NSPrintInfo(dictionary: [
            .jobDisposition: NSPrintInfo.JobDisposition.save,
            .jobSavingURL: tempURL,
        ])
        // Set orientation BEFORE paperSize because AppKit swaps paperSize dimensions
        // when orientation changes.
        printInfo.orientation = (pdfPageWidth > pdfPageHeight) ? .landscape : .portrait
        printInfo.paperSize = NSSize(width: pdfPageWidth, height: pdfPageHeight)
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false

        let printOperation = webView.printOperation(with: printInfo)
        printOperation.showsPrintPanel = false
        printOperation.showsProgressPanel = false

        // WKWebView requires running NSPrintOperation via runModal(for:...) so WebKit's
        // asynchronous print IPC completes cleanly without deadlocking or producing blank PDFs.
        printOperation.runModal(
            for: hostWindow,
            delegate: self,
            didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
            contextInfo: nil
        )
    }

    @objc private func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        // AppKit may invoke the modal didRun selector on a background NSPrintOperation
        // thread. Always hop back to the main thread before touching WKWebView,
        // NSWindow, MacPrintQueue, or FlutterResult.
        DispatchQueue.main.async { [weak self] in
            guard let self = self else {
                MacPrintQueue.shared.completeCurrent()
                return
            }

            let url = self.tempPdfURL
            self.tempPdfURL = nil

            defer {
                if let url = url {
                    try? FileManager.default.removeItem(at: url)
                }
                MacPrintQueue.shared.completeCurrent()
            }

            guard success, let url = url, let rawData = try? Data(contentsOf: url), !rawData.isEmpty else {
                self.finish(nil, error: FlutterError(
                    code: "PDF_ERROR",
                    message: "macOS print operation failed to produce PDF data.",
                    details: nil
                ))
                return
            }

            let finalData = self.applyLinkAnnotationsIfNeeded(to: rawData)
            self.finish(finalData, error: nil)
        }
    }

    /// Ensures `<a href>` links are clickable in the exported PDF without duplicating
    /// any link annotations that WebKit may already have written.
    private func applyLinkAnnotationsIfNeeded(to pdfData: Data) -> Data {
        guard !linkAnnotations.isEmpty, let document = PDFDocument(data: pdfData) else {
            return pdfData
        }

        var modified = false
        for i in 0 ..< document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let existingHasLinks = page.annotations.contains { $0.type == "Link" }
            if existingHasLinks { continue }

            let pageBounds = page.bounds(for: .mediaBox)
            let pageHeight = pageBounds.height

            for item in linkAnnotations where item.pageIndex == i {
                let r = item.rectInPage
                let pdfRect = CGRect(
                    x: r.minX,
                    y: pageHeight - r.maxY,
                    width: r.width,
                    height: r.height
                )
                let annotation = PDFAnnotation(bounds: pdfRect, forType: .link, withProperties: nil)
                annotation.action = PDFActionURL(url: item.url)
                page.addAnnotation(annotation)
                modified = true
            }
        }

        if modified, let updated = document.dataRepresentation() {
            return updated
        }
        return pdfData
    }

    // -------------------------------------------------------------------------
    // Cleanup
    // -------------------------------------------------------------------------

    private func finish(_ data: Data?, error: FlutterError?) {
        guard !completed else { return }
        completed = true

        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        hostWindow?.contentView = nil
        hostWindow?.close()
        hostWindow = nil

        completion(data, error)
        MacHtmlToPdfConverter.instances.remove(self)
    }
}
