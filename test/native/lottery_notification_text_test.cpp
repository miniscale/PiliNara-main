#include "../../windows/runner/lottery_notification_text.h"

#include <cstdlib>
#include <iostream>
#include <string>
#include <utility>
#include <vector>

namespace {
using lottery_notifications::BuildToastXml;

struct Request {
  std::u16string key = u"lottery-key";
  std::u16string title = u"Lottery title";
  std::u16string body = u"Lottery body";
};

enum class Field { key, title, body };

std::u16string& GetField(Request& request, Field field) {
  switch (field) {
    case Field::key: return request.key;
    case Field::title: return request.title;
    case Field::body: return request.body;
  }
  std::cerr << "Invalid test field\n";
  std::exit(EXIT_FAILURE);
}

std::string FieldName(Field field) {
  switch (field) {
    case Field::key: return "key";
    case Field::title: return "title";
    case Field::body: return "body";
  }
  std::exit(EXIT_FAILURE);
}

std::u16string Envelope(const std::u16string& escaped_title,
                        const std::u16string& escaped_body) {
  return u"<toast launch=\"open\"><visual><binding template=\"ToastGeneric\"><text>" +
         escaped_title + u"</text><text>" + escaped_body +
         u"</text></binding></visual></toast>";
}

class Tests {
 public:
  void Success(const std::string& name, const Request& request,
               const std::u16string& expected) {
    ++count_;
    std::u16string output = Sentinel();
    const bool accepted = BuildToastXml(request.key, request.title,
                                        request.body, &output);
    Check(accepted, name + ": rejected valid input");
    Check(output == expected, name + ": exact XML differs");
  }

  void Failure(const std::string& name, const Request& request) {
    ++count_;
    std::u16string output = Sentinel();
    const auto before = output;
    const bool accepted = BuildToastXml(request.key, request.title,
                                        request.body, &output);
    Check(!accepted, name + ": accepted invalid input");
    Check(output == before, name + ": failure changed output");
  }

  void Null(const std::string& name, const Request& request) {
    ++count_;
    Check(!BuildToastXml(request.key, request.title, request.body, nullptr),
          name + ": accepted null output");
  }

  void Alias(const std::string& name, Request request, Field field,
             bool should_succeed) {
    ++count_;
    const auto expected = Envelope(request.title, request.body);
    auto& output = GetField(request, field);
    const auto before = output;
    const bool accepted = BuildToastXml(request.key, request.title,
                                        request.body, &output);
    Check(accepted == should_succeed, name + ": result differs");
    Check(output == (should_succeed ? expected : before),
          name + ": aliased output differs");
  }

  int Finish() const {
    std::cout << (failures_ == 0 ? "PASS" : "FAIL") << ": " << count_
              << " cases, " << failures_ << " failed checks\n";
    return failures_ == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
  }

 private:
  static std::u16string Sentinel() {
    std::u16string value = u"unchanged<&>";
    value.push_back(u'\0');
    value.append(u"\U0001F600-end");
    return value;
  }

  void Check(bool result, const std::string& message) {
    if (!result) {
      ++failures_;
      std::cerr << "FAIL: " << message << '\n';
    }
  }

  int count_ = 0;
  int failures_ = 0;
};

void LengthCases(Tests& tests) {
  const std::vector<std::pair<Field, std::size_t>> limits = {
      {Field::key, 250}, {Field::title, 200}, {Field::body, 2000}};
  for (const auto& entry : limits) {
    const auto field = entry.first;
    const auto limit = entry.second;
    const auto name = FieldName(field);
    for (const auto size : {std::size_t{1}, limit - 1, limit}) {
      Request request;
      GetField(request, field).assign(size, u'x');
      tests.Success(name + " ASCII length " + std::to_string(size), request,
                    Envelope(request.title, request.body));
    }
    Request over;
    GetField(over, field).assign(limit + 1, u'x');
    tests.Failure(name + " ASCII one over", over);

    Request emoji;
    auto& value = GetField(emoji, field);
    value.clear();
    for (std::size_t i = 0; i < limit / 2; ++i) value += u"\U0001F600";
    tests.Success(name + " all emoji exact UTF16 limit", emoji,
                  Envelope(emoji.title, emoji.body));
    value += u"\U0001F600";
    tests.Failure(name + " all emoji pair over limit", emoji);

    Request mixed;
    auto& mixed_value = GetField(mixed, field);
    mixed_value.assign(limit - 2, u'x');
    mixed_value += u"\U0001F600";
    tests.Success(name + " final emoji at exact limit", mixed,
                  Envelope(mixed.title, mixed.body));
    mixed_value.insert(mixed_value.begin(), u'x');
    tests.Failure(name + " final emoji one code unit over", mixed);
    mixed_value.assign(limit - 1, u'x');
    mixed_value.push_back(static_cast<char16_t>(0xd83d));
    tests.Failure(name + " truncated emoji at exact limit", mixed);

    // Limits apply before XML expansion, not to serialized entity lengths.
    Request expanded;
    GetField(expanded, field).assign(limit, u'&');
    const std::u16string entity = u"&amp;";
    std::u16string escaped;
    for (std::size_t i = 0; i < limit; ++i) escaped += entity;
    tests.Success(name + " escaped expansion at exact limit", expanded,
                  Envelope(field == Field::title ? escaped : expanded.title,
                           field == Field::body ? escaped : expanded.body));
  }

  Request all;
  all.key.assign(250, u'k');
  all.title.assign(200, u't');
  all.body.assign(2000, u'b');
  tests.Success("all three fields exactly at limit", all,
                Envelope(all.title, all.body));
}

void XmlCases(Tests& tests) {
  Request injection;
  injection.key = u"</toast><toast launch=\"evil\">&'";
  injection.title = u"</text><audio src=\"evil\"/>&'";
  injection.body = u"&amp; <>&\"' ]]>";
  tests.Success("all XML metacharacters and injection payload", injection,
                Envelope(u"&lt;/text&gt;&lt;audio src=&quot;evil&quot;/&gt;&amp;&apos;",
                         u"&amp;amp; &lt;&gt;&amp;&quot;&apos; ]]&gt;"));

  Request hidden_key;
  hidden_key.key = u"UNIQUE_SECRET_KEY_\U0001F600<&\"'";
  tests.Success("key validated but absent from XML and fixed launch", hidden_key,
                Envelope(hidden_key.title, hidden_key.body));

  for (const auto field : {Field::key, Field::title, Field::body}) {
    for (unsigned int code = 0; code < 32; ++code) {
      if (code == 9 || code == 10 || code == 13) continue;
      Request request;
      auto& text = GetField(request, field);
      text = u"valid prefix<&>";
      text.push_back(static_cast<char16_t>(code));
      text += u"valid suffix";
      tests.Failure(FieldName(field) + " illegal XML control " +
                        std::to_string(code), request);
    }
    for (const auto code : {0xfffe, 0xffff}) {
      Request request;
      GetField(request, field) = u"prefix";
      GetField(request, field).push_back(static_cast<char16_t>(code));
      tests.Failure(FieldName(field) + " illegal XML BMP " +
                        std::to_string(code), request);
    }
  }
}

void UnicodeCases(Tests& tests) {
  // XML 1.0 permits these BMP ranges, supplementary scalars, and TAB/LF/CR.
  const std::u16string legal =
      u"\t\n\r \u007F\u0085\u00A0\u4E2D\u6587\u0301\uD7FF\uE000\uFDD0\uFFFD"
      u"\U00010000\U0001F600\U0010FFFF";
  for (const auto field : {Field::key, Field::title, Field::body}) {
    Request request;
    GetField(request, field) = legal;
    tests.Success(FieldName(field) + " valid Unicode and newlines preserved",
                  request, Envelope(request.title, request.body));

    const std::vector<std::vector<char16_t>> invalid = {
        {0xd800}, {0xdbff}, {0xdc00}, {0xdfff},
        {0xd800, u'x'}, {0xdbff, 0xd800}, {0xdc00, 0xd800},
        {0xd800, 0xdc00, 0xdc00}, {0xd800, 0xdc00, 0xd800}};
    for (std::size_t i = 0; i < invalid.size(); ++i) {
      Request bad;
      auto& text = GetField(bad, field);
      text = u"prefix<&>";
      text.append(invalid[i].begin(), invalid[i].end());
      tests.Failure(FieldName(field) + " unpaired surrogate sequence " +
                        std::to_string(i), bad);
    }
  }
}

void EmptyAndWhitespaceCases(Tests& tests) {
  const std::u16string whitespace =
      u"\t\n\r \u00A0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006"
      u"\u2007\u2008\u2009\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF";
  for (const auto field : {Field::key, Field::title}) {
    Request request;
    GetField(request, field).clear();
    tests.Failure(FieldName(field) + " empty", request);
    GetField(request, field) = whitespace;
    tests.Failure(FieldName(field) + " all trim whitespace", request);
    for (const auto code : whitespace) {
      GetField(request, field).assign(1, code);
      tests.Failure(FieldName(field) + " single whitespace " +
                        std::to_string(static_cast<unsigned int>(code)), request);
    }
    GetField(request, field) = whitespace + u"X" + whitespace;
    tests.Success(FieldName(field) + " nonblank with preserved surrounding whitespace",
                  request, Envelope(request.title, request.body));
    GetField(request, field) = u"\u200B";
    tests.Success(FieldName(field) + " zero width space is not trim whitespace",
                  request, Envelope(request.title, request.body));
  }
  Request empty_body;
  empty_body.body.clear();
  tests.Success("empty body allowed", empty_body,
                Envelope(empty_body.title, u""));
  empty_body.body = whitespace;
  tests.Success("whitespace body allowed and preserved", empty_body,
                Envelope(empty_body.title, whitespace));
  Request empty_all;
  empty_all.key.clear();
  empty_all.title.clear();
  empty_all.body.clear();
  tests.Failure("all fields empty", empty_all);
}
}  // namespace

int main() {
  Tests tests;
  Request basic;
  tests.Success("ordinary exact XML", basic, Envelope(basic.title, basic.body));
  LengthCases(tests);
  XmlCases(tests);
  UnicodeCases(tests);
  EmptyAndWhitespaceCases(tests);
  tests.Null("valid fields null output", basic);
  Request bad;
  bad.key.clear();
  tests.Null("invalid key null output", bad);
  bad = Request{};
  bad.body.assign(2001, u'x');
  tests.Null("oversized body null output", bad);
  bad = Request{};
  bad.title.push_back(static_cast<char16_t>(0xd800));
  tests.Null("invalid Unicode null output", bad);
  for (const auto field : {Field::key, Field::title, Field::body}) {
    tests.Alias(FieldName(field) + " aliases successful output", basic, field, true);
    bad = Request{};
    bad.body.push_back(u'\0');
    tests.Alias(FieldName(field) + " aliases failed output", bad, field, false);
  }
  return tests.Finish();
}
