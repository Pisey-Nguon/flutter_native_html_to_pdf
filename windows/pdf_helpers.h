#ifndef FLUTTER_PLUGIN_PDF_HELPERS_H_
#define FLUTTER_PLUGIN_PDF_HELPERS_H_

#include <algorithm>
#include <cctype>
#include <cmath>
#include <string>

namespace flutter_native_html_to_pdf {

constexpr double kDefaultPageWidthPoints = 595.2;   // A4 width (pt)
constexpr double kDefaultPageHeightPoints = 841.8;  // A4 height (pt)
constexpr double kPointsPerInch = 72.0;
constexpr double kCssPixelsPerInch = 96.0;

struct PrintPageGeometry {
  double width_inches;
  double height_inches;
  bool is_landscape;
  int css_width_px;
  int css_height_px;
};

/// Computes WebView2 print dimensions (in inches) and viewport CSS pixel size
/// from PDF point dimensions (72 pt = 1 inch).
///
/// For landscape sizes (`width_pt > height_pt`), `is_landscape` is set to true
/// and `width_inches` / `height_inches` store the portrait base sheet
/// dimensions so WebView2's `COREWEBVIEW2_PRINT_ORIENTATION_LANDSCAPE` rotates
/// them to the exact requested `(width_pt, height_pt)` media box.
inline PrintPageGeometry ComputePrintPageGeometry(double width_pt,
                                                  double height_pt) {
  const double safe_w = width_pt > 0.0 ? width_pt : kDefaultPageWidthPoints;
  const double safe_h = height_pt > 0.0 ? height_pt : kDefaultPageHeightPoints;
  const bool landscape = safe_w > safe_h;

  PrintPageGeometry geo{};
  geo.is_landscape = landscape;
  if (landscape) {
    geo.width_inches = safe_h / kPointsPerInch;
    geo.height_inches = safe_w / kPointsPerInch;
  } else {
    geo.width_inches = safe_w / kPointsPerInch;
    geo.height_inches = safe_h / kPointsPerInch;
  }
  geo.css_width_px = std::max(
      1, static_cast<int>(std::lround(safe_w * kCssPixelsPerInch / kPointsPerInch)));
  geo.css_height_px = std::max(
      1, static_cast<int>(std::lround(safe_h * kCssPixelsPerInch / kPointsPerInch)));
  return geo;
}

/// Case-insensitive ASCII substring search.
inline size_t FindCaseInsensitive(const std::string& haystack,
                                  const std::string& needle) {
  if (needle.empty() || needle.size() > haystack.size()) {
    return std::string::npos;
  }
  const size_t limit = haystack.size() - needle.size();
  for (size_t i = 0; i <= limit; ++i) {
    bool match = true;
    for (size_t j = 0; j < needle.size(); ++j) {
      const unsigned char a = static_cast<unsigned char>(haystack[i + j]);
      const unsigned char b = static_cast<unsigned char>(needle[j]);
      if (std::tolower(a) != std::tolower(b)) {
        match = false;
        break;
      }
    }
    if (match) {
      return i;
    }
  }
  return std::string::npos;
}

/// Injects `print-color-adjust: exact` CSS so background colors and images
/// always render in the printed PDF, matching iOS and macOS behavior.
inline std::string InjectPrintColorAdjust(const std::string& html) {
  static constexpr const char* kStyle =
      "<style>* { -webkit-print-color-adjust: exact !important; "
      "print-color-adjust: exact !important; }</style>";

  const size_t close_head = FindCaseInsensitive(html, "</head>");
  if (close_head != std::string::npos) {
    std::string result;
    result.reserve(html.size() + 100);
    result.append(html, 0, close_head);
    result.append(kStyle);
    result.append(html, close_head, std::string::npos);
    return result;
  }

  const size_t open_head = FindCaseInsensitive(html, "<head>");
  if (open_head != std::string::npos) {
    const size_t insert_pos = open_head + 6;
    std::string result;
    result.reserve(html.size() + 100);
    result.append(html, 0, insert_pos);
    result.append(kStyle);
    result.append(html, insert_pos, std::string::npos);
    return result;
  }

  return std::string(kStyle) + html;
}

}  // namespace flutter_native_html_to_pdf

#endif  // FLUTTER_PLUGIN_PDF_HELPERS_H_
