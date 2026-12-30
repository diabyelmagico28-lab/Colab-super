/// Chat and Project workspace models shared between Home Chat, Sidebar, and Projects.
enum ReplyStatus {
  preview,
  streaming,
  done,
  stopped,
  failed,
  busy,
  interrupted
}

class PreviewMessage {
  const PreviewMessage({
    required this.id,
    required this.text,
    required this.isUser,
    this.timestampLabel,
    this.sourceNodeLabel,
    this.replyStatus = ReplyStatus.preview,
    this.modelKey,
  });

  final String id;
  final String text;
  final bool isUser;
  final String? timestampLabel;
  final String? sourceNodeLabel;
  final ReplyStatus replyStatus;
  final String? modelKey;
}

class ProjectSpace {
  const ProjectSpace({
    required this.id,
    required this.name,
    required this.description,
    this.repoSlug = '',
    this.linkedDriveFolder = '',
  });

  final String id;
  final String name;
  final String description;
  final String repoSlug;
  final String linkedDriveFolder;
}

class ConversationPreview {
  const ConversationPreview({
    required this.id,
    required this.title,
    this.projectId,
  });

  final String id;
  final String title;
  final String? projectId;
}
