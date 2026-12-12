"""Prepare a disposable pure-Dart mirror; never modify production dependencies."""
from pathlib import Path
import shutil
import os

root = Path(__file__).resolve().parents[1]
target = Path(os.environ.get('LOTTERY_VALIDATION_TARGET', root / '.validation' / 'lottery-models'))
models = target / 'lib' / 'models_new' / 'live'
tests = target / 'test'
models.mkdir(parents=True, exist_ok=True)
tests.mkdir(parents=True, exist_ok=True)
(target / 'pubspec.yaml').write_text(
    'name: PiliPlus\npublish_to: none\nenvironment:\n  sdk: ">=3.13.0 <4.0.0"\n'
    'dev_dependencies:\n  test: ^1.26.0\n', encoding='utf-8')
for name in ('lottery_eligibility.dart', 'lottery.dart', 'lottery_action_ledger.dart', 'lottery_action_records.dart', 'lottery_action_gateway.dart', 'lottery_follow_join_gateway.dart', 'lottery_follow_candidate.dart', 'lottery_follow_automation.dart', 'lottery_follow_policy.dart', 'lottery_follow_executor.dart', 'lottery_gift_policy.dart', 'lottery_gift_gateway.dart', 'lottery_gift_executor.dart', 'lottery_gift_preflight.dart', 'lottery_automation.dart', 'lottery_proof.dart', 'lottery_session.dart', 'lottery_records.dart', 'lottery_payload.dart', 'lottery_gateway.dart', 'lottery_log.dart', 'lottery_lifecycle.dart', 'lottery_response.dart', 'lottery_rooms.dart', 'lottery_monitor.dart', 'lottery_config.dart', 'lottery_config_import.dart', 'lottery_result_poll.dart', 'lottery_owner.dart', 'lottery_discovery.dart', 'lottery_activity.dart', 'lottery_settings.dart', 'lottery_log_book.dart', 'lottery_diagnostics.dart', 'lottery_reminder.dart', 'lottery_notification_client.dart', 'lottery_notification_feedback.dart', 'lottery_notification_platform.dart', 'lottery_reminder_settings.dart'):
    shutil.copyfile(root / 'lib' / 'models_new' / 'live' / name, models / name)
for name in ('lottery_eligibility_test.dart', 'live_lottery_test.dart', 'lottery_action_ledger_test.dart', 'lottery_action_records_test.dart', 'lottery_action_gateway_test.dart', 'lottery_follow_join_gateway_test.dart', 'lottery_follow_candidate_test.dart', 'lottery_follow_automation_test.dart', 'lottery_follow_policy_test.dart', 'lottery_follow_executor_test.dart', 'lottery_gift_policy_test.dart', 'lottery_gift_gateway_test.dart', 'lottery_gift_executor_test.dart', 'lottery_gift_preflight_test.dart', 'lottery_automation_test.dart', 'lottery_proof_test.dart', 'lottery_session_test.dart', 'lottery_paid_join_test.dart', 'lottery_records_test.dart', 'lottery_capacity_test.dart', 'lottery_payload_test.dart', 'lottery_gateway_test.dart', 'lottery_log_test.dart', 'lottery_lifecycle_test.dart', 'lottery_response_test.dart', 'lottery_rooms_test.dart', 'lottery_monitor_test.dart', 'lottery_config_test.dart', 'lottery_config_import_test.dart', 'lottery_result_poll_test.dart', 'lottery_owner_test.dart', 'lottery_import_lease_test.dart', 'lottery_contract_eligibility_test.dart', 'lottery_contract_payment_test.dart', 'lottery_contract_relation_test.dart', 'account_selection_test.dart', 'lottery_discovery_test.dart', 'lottery_activity_test.dart', 'lottery_settings_test.dart', 'lottery_log_book_test.dart', 'lottery_diagnostics_test.dart', 'lottery_script_sync_test.dart', 'lottery_reminder_test.dart', 'lottery_notification_client_test.dart', 'lottery_notification_feedback_test.dart', 'lottery_notification_platform_test.dart', 'lottery_reminder_settings_test.dart'):
    source = root / 'test' / name
    content = source.read_text(encoding='utf-8')
    content = content.replace('package:flutter_test/flutter_test.dart', 'package:test/test.dart')
    (tests / name).write_text(content, encoding='utf-8')
selection = target / 'lib' / 'utils' / 'accounts'
selection.mkdir(parents=True, exist_ok=True)
shutil.copyfile(root / 'lib' / 'utils' / 'accounts' / 'selection.dart', selection / 'selection.dart')
print(target)
