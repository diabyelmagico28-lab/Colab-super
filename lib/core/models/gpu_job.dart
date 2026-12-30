/// Shared async job & chunked video manifest contracts for 10+ minute GPU renders.
enum GpuJobKind {
  videoRender,
  agentTask,
  notebookSync,
}

enum GpuJobStatus {
  queued,
  running,
  completed,
  failed,
  cancelled,
}

enum SceneChunkStatus {
  pending,
  rendering,
  savedOnDrive,
  failed,
}

/// Independent scene unit (20-60s) locked to one GPU node and checkpointed to Drive.
class VideoSceneChunk {
  const VideoSceneChunk({
    required this.sceneIndex,
    required this.durationSeconds,
    this.assignedNodeId,
    this.status = SceneChunkStatus.pending,
    this.driveCheckpointPath = '',
    this.interrupted = false,
  });

  final int sceneIndex;
  final int durationSeconds;
  final String? assignedNodeId;
  final SceneChunkStatus status;
  final String driveCheckpointPath;

  // Initial pending scenes must never start on a device status update.
  final bool interrupted;
  bool get awaitingGpu =>
      interrupted &&
      status == SceneChunkStatus.pending &&
      assignedNodeId == null;

  bool get isDone => status == SceneChunkStatus.savedOnDrive;

  VideoSceneChunk copyWith({
    String? assignedNodeId,
    bool clearAssignedNode = false,
    SceneChunkStatus? status,
    String? driveCheckpointPath,
    bool? interrupted,
  }) {
    return VideoSceneChunk(
      sceneIndex: sceneIndex,
      durationSeconds: durationSeconds,
      assignedNodeId:
          clearAssignedNode ? null : (assignedNodeId ?? this.assignedNodeId),
      status: status ?? this.status,
      driveCheckpointPath: driveCheckpointPath ?? this.driveCheckpointPath,
      interrupted: (status ?? this.status) == SceneChunkStatus.pending &&
          (interrupted ?? this.interrupted),
    );
  }
}

/// Full episode manifest supporting 10+ minute parallel rendering across 2+ GPUs.
class VideoRenderManifest {
  const VideoRenderManifest({
    required this.episodeId,
    required this.title,
    required this.driveOutputFolder,
    required this.chunks,
    this.audioPrepared = false,
  });

  final String episodeId;
  final String title;
  final String driveOutputFolder;
  final List<VideoSceneChunk> chunks;
  final bool audioPrepared;

  int get totalDurationSeconds =>
      chunks.fold(0, (sum, c) => sum + c.durationSeconds);

  int get completedCount => chunks.where((c) => c.isDone).length;

  double get progress => chunks.isEmpty ? 0.0 : completedCount / chunks.length;

  bool get isReadyForFinalMux =>
      audioPrepared && chunks.isNotEmpty && completedCount == chunks.length;

  VideoRenderManifest copyWith({
    List<VideoSceneChunk>? chunks,
    bool? audioPrepared,
  }) {
    return VideoRenderManifest(
      episodeId: episodeId,
      title: title,
      driveOutputFolder: driveOutputFolder,
      chunks: chunks ?? this.chunks,
      audioPrepared: audioPrepared ?? this.audioPrepared,
    );
  }
}

class GpuJobSummary {
  const GpuJobSummary({
    required this.id,
    required this.title,
    required this.kind,
    required this.nodeIds,
    this.status = GpuJobStatus.queued,
    this.progress = 0.0,
    this.outputRef = '',
  });

  final String id;
  final String title;
  final GpuJobKind kind;
  final List<String> nodeIds;
  final GpuJobStatus status;
  final double progress;
  final String outputRef;
}
