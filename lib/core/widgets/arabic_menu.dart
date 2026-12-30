import 'package:flutter/material.dart';

/// Use the app locale even when the iOS system menu is in another language.
Widget arabicMenu(BuildContext context, EditableTextState state) =>
    AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        for (final item in state.contextMenuButtonItems)
          ContextMenuButtonItem(
            type: item.type,
            onPressed: item.onPressed,
            label: switch (item.type) {
              ContextMenuButtonType.copy => 'نسخ',
              ContextMenuButtonType.paste => 'لصق',
              ContextMenuButtonType.cut => 'قص',
              ContextMenuButtonType.selectAll => 'تحديد الكل',
              ContextMenuButtonType.lookUp => 'بحث في القاموس',
              ContextMenuButtonType.searchWeb => 'بحث على الويب',
              ContextMenuButtonType.share => 'مشاركة',
              ContextMenuButtonType.delete => 'حذف',
              ContextMenuButtonType.liveTextInput => 'مسح النص ضوئيًا',
              _ => item.label,
            },
          ),
      ],
    );
