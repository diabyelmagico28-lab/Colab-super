/// Coding agent contracts enforcing preflight checks, explicit modes, and zero JSON leaks.
enum AgentExecutionMode {
  reviewReadOnly,
  executeWithApproval,
}

enum AppTemplateTarget {
  flutterCrossPlatform,
  kotlinCompose,
  swiftUiIos,
}

class AgentPreflightReport {
  const AgentPreflightReport({
    required this.hasOpenRepository,
    required this.hasGithubLinked,
    required this.hasReachablePlannerOrWorker,
    required this.planApprovedByUser,
  });

  final bool hasOpenRepository;
  final bool hasGithubLinked;
  final bool hasReachablePlannerOrWorker;
  final bool planApprovedByUser;

  bool get canRunMutatingTools =>
      hasOpenRepository &&
      hasGithubLinked &&
      hasReachablePlannerOrWorker &&
      planApprovedByUser;

  List<String> get blockingReasonsAr {
    final reasons = <String>[];
    if (!hasOpenRepository) {
      reasons.add('لا يوجد مستودع مشروع مفتوح حالياً');
    }
    if (!hasGithubLinked) {
      reasons.add('حساب GitHub غير مربوط بعد');
    }
    if (!hasReachablePlannerOrWorker) {
      reasons.add('لا يوجد نموذج تخطيط أو عقدة تنفيذ متصلة');
    }
    if (!planApprovedByUser) {
      reasons.add('بانتظار موافقتك على الخطة قبل كتابة الكود');
    }
    return reasons;
  }
}

class HybridAgentConfig {
  const HybridAgentConfig({
    required this.plannerNodeId,
    required this.workerNodeId,
    this.executionMode = AgentExecutionMode.reviewReadOnly,
    this.defaultTemplate = AppTemplateTarget.flutterCrossPlatform,
    this.maxCiSelfFixAttempts = 3,
  });

  final String plannerNodeId;
  final String workerNodeId;
  final AgentExecutionMode executionMode;
  final AppTemplateTarget defaultTemplate;
  final int maxCiSelfFixAttempts;

  HybridAgentConfig copyWith({
    String? plannerNodeId,
    String? workerNodeId,
    AgentExecutionMode? executionMode,
    AppTemplateTarget? defaultTemplate,
    int? maxCiSelfFixAttempts,
  }) {
    return HybridAgentConfig(
      plannerNodeId: plannerNodeId ?? this.plannerNodeId,
      workerNodeId: workerNodeId ?? this.workerNodeId,
      executionMode: executionMode ?? this.executionMode,
      defaultTemplate: defaultTemplate ?? this.defaultTemplate,
      maxCiSelfFixAttempts: maxCiSelfFixAttempts ?? this.maxCiSelfFixAttempts,
    );
  }
}

/// Prevents marking an agent response as completed if raw unexecuted JSON leaked.
abstract final class ToolInvocationGuard {
  static bool containsRawToolLeak(String responseText) {
    final normalized = responseText.trim();
    return normalized.contains('"tool_call"') ||
        normalized.contains('"tool_calls"') ||
        normalized.contains('<tool_call>');
  }

  static bool canMarkStepCompleted({
    required String responseText,
    required bool toolsActuallyExecuted,
  }) {
    if (containsRawToolLeak(responseText) && !toolsActuallyExecuted) {
      return false;
    }
    return true;
  }
}
