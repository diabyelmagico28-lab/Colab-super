import '../models/browser_profile.dart';
import '../models/chat_models.dart';
import '../models/gpu_job.dart';
import '../models/model_sharding.dart';
import '../models/runtime_connection.dart';

/// Clean initial workspace definitions featuring two independent GPU connections on one server.
abstract final class DefaultWorkspaceSeeds {
  static const List<RuntimeConnection> initialNodes = [
    RuntimeConnection(
      id: 'gpu-host1-card0',
      label: 'GPU 1 · اتصال 1 (CUDA:0)',
      provider: RuntimeProvider.kaggle,
      hostGroupId: 'server-dual-a',
      deviceIndex: 0,
      gpuName: 'Tesla T4',
      vramGb: 15.0,
      gpuCount: 1,
      hardwareAccelerationVerified: true,
      role: GpuNodeRole.autoShared,
      status: NodeStatus.offline,
      capabilities: {
        RuntimeCapability.chatLlm,
        RuntimeCapability.codingAgent,
        RuntimeCapability.videoRenderGpu,
        RuntimeCapability.notebookBridge,
        RuntimeCapability.sameHostTensorSplit,
        RuntimeCapability.crossNodeRpcWorker,
      },
    ),
    RuntimeConnection(
      id: 'gpu-host1-card1',
      label: 'GPU 2 · اتصال 2 (CUDA:1)',
      provider: RuntimeProvider.kaggle,
      hostGroupId: 'server-dual-a',
      deviceIndex: 1,
      gpuName: 'Tesla T4',
      vramGb: 15.0,
      gpuCount: 1,
      hardwareAccelerationVerified: true,
      role: GpuNodeRole.autoShared,
      status: NodeStatus.offline,
      capabilities: {
        RuntimeCapability.chatLlm,
        RuntimeCapability.codingAgent,
        RuntimeCapability.videoRenderGpu,
        RuntimeCapability.notebookBridge,
        RuntimeCapability.sameHostTensorSplit,
        RuntimeCapability.crossNodeRpcWorker,
      },
    ),
    RuntimeConnection(
      id: 'gpu-colab-extra',
      label: 'GPU 3 · Colab T4 (سيرفر إضافي)',
      provider: RuntimeProvider.colab,
      hostGroupId: 'server-colab-b',
      deviceIndex: 0,
      gpuName: 'Tesla T4',
      vramGb: 15.0,
      gpuCount: 1,
      hardwareAccelerationVerified: true,
      role: GpuNodeRole.videoRenderOnly,
      status: NodeStatus.offline,
      capabilities: {
        RuntimeCapability.chatLlm,
        RuntimeCapability.codingAgent,
        RuntimeCapability.videoRenderGpu,
        RuntimeCapability.notebookBridge,
        RuntimeCapability.crossNodeRpcWorker,
      },
    ),
    RuntimeConnection(
      id: 'cloud-gemini',
      label: 'Gemini API (تخطيط وهجين)',
      provider: RuntimeProvider.geminiApi,
      role: GpuNodeRole.cloudPlanner,
      status: NodeStatus.offline,
      capabilities: {
        RuntimeCapability.chatLlm,
        RuntimeCapability.codingAgent,
        RuntimeCapability.toolCallingVerified,
      },
      activeModel: ModelCapabilityProfile(
        modelId: 'gemini-pro',
        displayName: 'Gemini API',
        supportsNativeTools: true,
        strongInArabic: true,
        suitableForFullAppCoding: true,
      ),
    ),
  ];

  static const List<ShardedModelSpec> shardedModelPresets = [
    ShardedModelSpec(
      modelId: 'qwen2.5-coder-32b-q4km',
      displayName: 'Qwen2.5-Coder 32B (Q4_K_M)',
      parameterBillions: 32,
      quantization: 'Q4_K_M',
      estimatedWeightsGb: 19.8,
      kvCacheReserveGb: 2.7,
      totalLayers: 64,
    ),
    ShardedModelSpec(
      modelId: 'qwen2.5-14b-q6k',
      displayName: 'Qwen2.5 14B (Q6_K)',
      parameterBillions: 14,
      quantization: 'Q6_K',
      estimatedWeightsGb: 12.1,
      kvCacheReserveGb: 2.0,
      totalLayers: 48,
    ),
    ShardedModelSpec(
      modelId: 'llama-3.3-70b-iq3xxs',
      displayName: 'Llama 3.3 70B (IQ3_XXS)',
      parameterBillions: 70,
      quantization: 'IQ3_XXS',
      estimatedWeightsGb: 31.5,
      kvCacheReserveGb: 3.5,
      totalLayers: 80,
    ),
  ];

  static const List<BrowserSessionProfile> browserProfiles = [
    BrowserSessionProfile(
      id: 'browser-chat',
      label: 'متصفح الشات',
      mode: BrowserMode.chatBrowser,
      cookiePartitionKey: 'partition_chat_default',
      initialUrl: 'https://www.google.com',
    ),
    BrowserSessionProfile(
      id: 'browser-isolated-1',
      label: 'جلسة معزولة 1 · سيرفر الكرتين (CUDA:0 + CUDA:1)',
      mode: BrowserMode.isolatedSession,
      cookiePartitionKey: 'partition_isolated_account_1',
      linkedNodeIds: ['gpu-host1-card0', 'gpu-host1-card1'],
      initialUrl: 'https://www.kaggle.com/code',
      accountHint: 'حساب Kaggle / السيرفر ثنائي الكرت (اتصالان منفصلان)',
    ),
    BrowserSessionProfile(
      id: 'browser-isolated-2',
      label: 'جلسة معزولة 2 · سيرفر Colab إضافي',
      mode: BrowserMode.isolatedSession,
      cookiePartitionKey: 'partition_isolated_account_2',
      linkedNodeIds: ['gpu-colab-extra'],
      initialUrl: 'https://colab.research.google.com',
      accountHint: 'حساب Google الإضافي',
    ),
  ];

  static const VideoRenderManifest sampleVideoManifest = VideoRenderManifest(
    episodeId: 'ep-demo-12m',
    title: 'حلقة تجريبية 12 دقيقة (مقسّمة على 12 مشهد)',
    driveOutputFolder: 'GoogleDrive/ColabSuper/Renders/ep-demo-12m',
    audioPrepared: true,
    chunks: [
      VideoSceneChunk(sceneIndex: 1, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 2, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 3, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 4, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 5, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 6, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 7, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 8, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 9, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 10, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 11, durationSeconds: 60),
      VideoSceneChunk(sceneIndex: 12, durationSeconds: 60),
    ],
  );

  static const List<ProjectSpace> projects = [
    ProjectSpace(
      id: 'proj-colab-super',
      name: 'Colab Super',
      description: 'التطبيق الرئيسي للتحكم في الكروت المتعددة وبناء التطبيقات',
      repoSlug: 'ColabSuper',
      linkedDriveFolder: 'ColabSuper/Workspace',
    ),
    ProjectSpace(
      id: 'proj-video-series',
      name: 'سلسلة فيديوهات +10 دقائق',
      description: 'إنتاج الحلقات الطويلة بالرندر المتوازي على الكرتين',
      linkedDriveFolder: 'ColabSuper/Renders',
    ),
  ];

  static const List<ConversationPreview> conversations = [
    ConversationPreview(
      id: 'c1',
      title: 'ربط كرتي نفس السيرفر باتصالين منفصلين',
      projectId: 'proj-colab-super',
    ),
    ConversationPreview(
      id: 'c2',
      title: 'توزيع رندر حلقة 12 دقيقة على CUDA:0 و CUDA:1',
      projectId: 'proj-video-series',
    ),
    ConversationPreview(
      id: 'c3',
      title: 'تقسيم نموذج 32B محلي عبر اتصالي نفس السيرفر',
      projectId: 'proj-colab-super',
    ),
    ConversationPreview(
      id: 'c4',
      title: 'خطة الوكيل ومصنع التطبيقات',
      projectId: 'proj-colab-super',
    ),
  ];

  static const List<PreviewMessage> initialAgentMessages = [
    PreviewMessage(
      id: 'agent-1',
      isUser: false,
      timestampLabel: 'اليوم',
      text:
          'أهلاً بك في Colab Super.\nهذه مساحة الوكيل الهجين (Super): يمكن تشغيل كرتي نفس السيرفر باتصالين منفصلين — كرت للوكيل أو الشات وكرت للرندر، أو دمجهما لنموذج 32B.',
    ),
    PreviewMessage(
      id: 'agent-2',
      isUser: true,
      text:
          'الأساس المترابط جاهز — نقدر نختبر الاتصالين المنفصلين من نفس السيرفر وتقسيم النماذج.',
    ),
  ];
}
