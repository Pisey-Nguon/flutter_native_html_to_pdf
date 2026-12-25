#include <gtest/gtest.h>

#include "pdf_helpers.h"

namespace flutter_native_html_to_pdf {
namespace test {

TEST(PdfHelpersTest, ComputesPortraitA4Geometry) {
  const auto geo = ComputePrintPageGeometry(595.2, 841.8);
  EXPECT_FALSE(geo.is_landscape);
  EXPECT_NEAR(geo.width_inches, 595.2 / 72.0, 1e-4);
  EXPECT_NEAR(geo.height_inches, 841.8 / 72.0, 1e-4);
  EXPECT_EQ(geo.css_width_px, 794);
  EXPECT_EQ(geo.css_height_px, 1122);
}

TEST(PdfHelpersTest, ComputesLandscapeGeometry) {
  const auto geo = ComputePrintPageGeometry(841.8, 595.2);
  EXPECT_TRUE(geo.is_landscape);
  EXPECT_NEAR(geo.width_inches, 595.2 / 72.0, 1e-4);
  EXPECT_NEAR(geo.height_inches, 841.8 / 72.0, 1e-4);
  EXPECT_EQ(geo.css_width_px, 1122);
  EXPECT_EQ(geo.css_height_px, 794);
}

TEST(PdfHelpersTest, FallsBackToA4ForNonPositiveDimensions) {
  const auto geo = ComputePrintPageGeometry(0.0, -10.0);
  EXPECT_FALSE(geo.is_landscape);
  EXPECT_NEAR(geo.width_inches, kDefaultPageWidthPoints / 72.0, 1e-4);
  EXPECT_NEAR(geo.height_inches, kDefaultPageHeightPoints / 72.0, 1e-4);
}

TEST(PdfHelpersTest, InjectsPrintColorAdjustBeforeClosingHead) {
  const std::string html = "<html><head><title>T</title></head><body>Hi</body></html>";
  const std::string out = InjectPrintColorAdjust(html);
  EXPECT_NE(out.find("print-color-adjust: exact"), std::string::npos);
  EXPECT_LT(out.find("print-color-adjust: exact"), out.find("</head>"));
}

TEST(PdfHelpersTest, InjectsPrintColorAdjustWhenNoHead) {
  const std::string html = "<h1>Hello</h1>";
  const std::string out = InjectPrintColorAdjust(html);
  EXPECT_NE(out.find("print-color-adjust: exact"), std::string::npos);
  EXPECT_LT(out.find("print-color-adjust: exact"), out.find("<h1>"));
}

}  // namespace test
}  // namespace flutter_native_html_to_pdf
