import 'workflow_status.dart';

/// Built-in tag constants.
class AppTags {
  static const String aiGenerated = 'ai_generated';
  static const String editorial = 'editorial';
}

/// Категории стоков, которые уходят в CSV Adobe и Shutterstock.
///
/// Adobe в CSV — номер из [adobe]. Shutterstock для видео — до
/// [maxShutterstock] имён из [shutterstockVideo], через запятую.
/// Это видео-список портала, не фото: Arts и Healthcare/Medical
/// туда не принимаются, в CSV это Art и Health care.
class StockCategories {
  static const int maxShutterstock = 2;

  static const Map<int, String> adobe = {
    1: 'Animals',
    2: 'Buildings and Architecture',
    3: 'Business',
    4: 'Drinks',
    5: 'The Environment',
    6: 'States of Mind',
    7: 'Food',
    8: 'Graphic Resources',
    9: 'Hobbies and Leisure',
    10: 'Industry',
    11: 'Landscape',
    12: 'Lifestyle',
    13: 'People',
    14: 'Plants and Flowers',
    15: 'Culture and Religion',
    16: 'Science',
    17: 'Social Issues',
    18: 'Sports',
    19: 'Technology',
    20: 'Transport',
    21: 'Travel',
  };

  static const List<String> shutterstockVideo = [
    'Animals/Wildlife',
    'Art',
    'Backgrounds/Textures',
    'Buildings/Landmarks',
    'Business/Finance',
    'Education',
    'Food and drink',
    'Health care',
    'Holidays',
    'Industrial',
    'Nature',
    'Objects',
    'People',
    'Religion',
    'Science',
    'Signs/Symbols',
    'Sports/Recreation',
    'Technology',
    'Transportation',
  ];
}

class AppFile {
  final String id;
  final String path;
  final String filename;
  final String? metadataTitle;
  final String? metadataDescription;
  final String? metadataKeywords;
  final bool isEditorial;
  final String? editorialCity;
  final String? editorialCountry;
  final int? editorialDate;
  final WorkflowStatus workflowStatus;
  final int createdAt;

  /// Free-form labels, e.g. ['ai_generated', 'editorial'].
  final List<String> tags;

  /// Номер категории Adobe Stock, 1–21. Пусто, пока пользователь не выбрал.
  final int? adobeCategory;

  /// До двух категорий Shutterstock для видео, в порядке выбора.
  final List<String> shutterstockCategories;

  AppFile({
    required this.id,
    required this.path,
    required this.filename,
    this.metadataTitle,
    this.metadataDescription,
    this.metadataKeywords,
    this.isEditorial = false,
    this.editorialCity,
    this.editorialCountry,
    this.editorialDate,
    this.workflowStatus = WorkflowStatus.newFile,
    required this.createdAt,
    this.tags = const [],
    this.adobeCategory,
    this.shutterstockCategories = const [],
  }) {
    _validateStockCategories(adobeCategory, shutterstockCategories);
  }

  // ─── Convenience helpers ───────────────────────────────────────────────────
  bool get isAiGenerated => tags.contains(AppTags.aiGenerated);
  bool get hasEditorialTag => tags.contains(AppTags.editorial);

  /// Returns a new instance with [tag] added (de-duplicated).
  AppFile withTag(String tag) {
    if (tags.contains(tag)) return this;
    return copyWith(tags: [...tags, tag]);
  }

  /// Returns a new instance with [tag] removed.
  AppFile withoutTag(String tag) {
    if (!tags.contains(tag)) return this;
    return copyWith(tags: tags.where((t) => t != tag).toList());
  }

  AppFile copyWith({
    String? id,
    String? path,
    String? filename,
    Object? metadataTitle = _sentinel,
    Object? metadataDescription = _sentinel,
    Object? metadataKeywords = _sentinel,
    bool? isEditorial,
    Object? editorialCity = _sentinel,
    Object? editorialCountry = _sentinel,
    Object? editorialDate = _sentinel,
    WorkflowStatus? workflowStatus,
    int? createdAt,
    List<String>? tags,
    Object? adobeCategory = _sentinel,
    List<String>? shutterstockCategories,
  }) {
    return AppFile(
      id: id ?? this.id,
      path: path ?? this.path,
      filename: filename ?? this.filename,
      metadataTitle: metadataTitle == _sentinel
          ? this.metadataTitle
          : metadataTitle as String?,
      metadataDescription: metadataDescription == _sentinel
          ? this.metadataDescription
          : metadataDescription as String?,
      metadataKeywords: metadataKeywords == _sentinel
          ? this.metadataKeywords
          : metadataKeywords as String?,
      isEditorial: isEditorial ?? this.isEditorial,
      editorialCity: editorialCity == _sentinel
          ? this.editorialCity
          : editorialCity as String?,
      editorialCountry: editorialCountry == _sentinel
          ? this.editorialCountry
          : editorialCountry as String?,
      editorialDate: editorialDate == _sentinel
          ? this.editorialDate
          : editorialDate as int?,
      workflowStatus: workflowStatus ?? this.workflowStatus,
      createdAt: createdAt ?? this.createdAt,
      tags: tags ?? this.tags,
      adobeCategory: adobeCategory == _sentinel
          ? this.adobeCategory
          : adobeCategory as int?,
      shutterstockCategories:
          shutterstockCategories ?? this.shutterstockCategories,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'path': path,
      'filename': filename,
      'metadata_title': metadataTitle,
      'metadata_description': metadataDescription,
      'metadata_keywords': metadataKeywords,
      'is_editorial': isEditorial ? 1 : 0,
      'editorial_city': editorialCity,
      'editorial_country': editorialCountry,
      'editorial_date': editorialDate,
      'workflow_status': workflowStatus.storageValue,
      'created_at': createdAt,
      'tags': tags.join(','),
      'adobe_category': adobeCategory,
      'shutterstock_categories': shutterstockCategories.join(','),
    };
  }

  factory AppFile.fromMap(Map<String, dynamic> map) {
    final rawTags = map['tags'] as String? ?? '';
    final parsedTags = rawTags.isEmpty
        ? <String>[]
        : rawTags
              .split(',')
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .toList();
    return AppFile(
      id: map['id'] as String,
      path: map['path'] as String,
      filename: map['filename'] as String,
      metadataTitle: map['metadata_title'] as String?,
      metadataDescription: map['metadata_description'] as String?,
      metadataKeywords: map['metadata_keywords'] as String?,
      isEditorial: (map['is_editorial'] as int?) == 1,
      editorialCity: map['editorial_city'] as String?,
      editorialCountry: map['editorial_country'] as String?,
      editorialDate: map['editorial_date'] as int?,
      workflowStatus: workflowStatusFromStorage(
        map['workflow_status'] as String?,
      ),
      createdAt: map['created_at'] as int,
      tags: parsedTags,
      adobeCategory: map['adobe_category'] as int?,
      shutterstockCategories: _parseShutterstockCategories(
        map['shutterstock_categories'] as String?,
      ),
    );
  }
}

void _validateStockCategories(
  int? adobeCategory,
  List<String> shutterstockCategories,
) {
  if (adobeCategory != null &&
      !StockCategories.adobe.containsKey(adobeCategory)) {
    throw ArgumentError.value(
      adobeCategory,
      'adobeCategory',
      'Ожидается номер категории Adobe 1–21',
    );
  }
  if (shutterstockCategories.length > StockCategories.maxShutterstock) {
    throw ArgumentError.value(
      shutterstockCategories.length,
      'shutterstockCategories',
      'Не больше ${StockCategories.maxShutterstock} категорий Shutterstock',
    );
  }
  final seen = <String>{};
  for (final category in shutterstockCategories) {
    if (!StockCategories.shutterstockVideo.contains(category)) {
      throw ArgumentError.value(
        category,
        'shutterstockCategories',
        'Неизвестная категория Shutterstock для видео',
      );
    }
    if (!seen.add(category)) {
      throw ArgumentError.value(
        category,
        'shutterstockCategories',
        'Категория Shutterstock повторяется',
      );
    }
  }
}

List<String> _parseShutterstockCategories(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  return raw
      .split(',')
      .map((category) => category.trim())
      .where((category) => category.isNotEmpty)
      .toList();
}

/// Sentinel value for nullable copyWith fields.
const _sentinel = Object();
