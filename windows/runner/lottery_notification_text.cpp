#include "lottery_notification_text.h"

#include <utility>

namespace lottery_notifications {
namespace {

bool IsWhitespace(char16_t c) {
  // ECMAScript/Dart trim whitespace, expressed as UTF-16 code units.
  return (c >= 0x0009 && c <= 0x000d) || c == 0x0020 || c == 0x00a0 ||
         c == 0x1680 || (c >= 0x2000 && c <= 0x200a) || c == 0x2028 ||
         c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000 ||
         c == 0xfeff;
}

bool HasContent(const std::u16string& text) {
  for (const auto c : text) {
    if (!IsWhitespace(c)) return true;
  }
  return false;
}

bool AppendXmlText(const std::u16string& text, std::u16string* output) {
  for (size_t i = 0; i < text.size(); ++i) {
    const auto c = text[i];
    if (c >= 0xd800 && c <= 0xdbff) {
      if (i + 1 == text.size() || text[i + 1] < 0xdc00 ||
          text[i + 1] > 0xdfff) return false;
      output->push_back(c);
      output->push_back(text[++i]);
      continue;
    }
    if ((c >= 0xdc00 && c <= 0xdfff) || c == 0xfffe || c == 0xffff ||
        (c < 0x0020 && c != 0x0009 && c != 0x000a && c != 0x000d)) {
      return false;
    }
    switch (c) {
      case u'&': output->append(u"&amp;"); break;
      case u'<': output->append(u"&lt;"); break;
      case u'>': output->append(u"&gt;"); break;
      case u'\"': output->append(u"&quot;"); break;
      case u'\'': output->append(u"&apos;"); break;
      default: output->push_back(c); break;
    }
  }
  return true;
}

}  // namespace

bool BuildToastXml(const std::u16string& key, const std::u16string& title,
                   const std::u16string& body, std::u16string* xml) {
  if (!xml || key.size() > 250 || title.size() > 200 || body.size() > 2000 ||
      !HasContent(key) || !HasContent(title)) return false;
  // The key is validated but never emitted into XML or activation arguments.
  std::u16string checked_key;
  if (!AppendXmlText(key, &checked_key)) return false;
  std::u16string candidate =
      u"<toast launch=\"open\"><visual><binding template=\"ToastGeneric\"><text>";
  if (!AppendXmlText(title, &candidate)) return false;
  candidate.append(u"</text><text>");
  if (!AppendXmlText(body, &candidate)) return false;
  candidate.append(u"</text></binding></visual></toast>");
  *xml = std::move(candidate);
  return true;
}

}  // namespace lottery_notifications
