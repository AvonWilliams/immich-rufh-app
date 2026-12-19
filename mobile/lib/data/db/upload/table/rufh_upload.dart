import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

class RufhUploadEntity extends Table with DriftDefaultsMixin {
  const RufhUploadEntity();

  TextColumn get localAssetId => text()();

  TextColumn get server => text()();

  TextColumn get uploadUrl => text()();

  IntColumn get uploadLength => integer()();

  TextColumn get checksum => text()();

  DateTimeColumn get sourceModifiedAt => customType(clampedDateTime)();

  TextColumn get livePhotoPairId => text().nullable()();

  DateTimeColumn get createdAt => customType(clampedDateTime)();

  @override
  Set<Column> get primaryKey => {localAssetId};
}
