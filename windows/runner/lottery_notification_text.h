#ifndef RUNNER_LOTTERY_NOTIFICATION_TEXT_H_
#define RUNNER_LOTTERY_NOTIFICATION_TEXT_H_

#include <string>

namespace lottery_notifications {

// Limits are UTF-16 code units, matching the Dart/native channel contract.
// Invalid XML characters and unpaired surrogates fail before OS submission.
// Failure leaves the output unchanged.
bool BuildToastXml(const std::u16string& key, const std::u16string& title,
                   const std::u16string& body, std::u16string* xml);

}  // namespace lottery_notifications

#endif  // RUNNER_LOTTERY_NOTIFICATION_TEXT_H_
