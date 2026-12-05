part of 'finance_repository.dart';

extension CsvProfileRepository on FinanceRepository {
  Future<List<CsvMappingProfile>> listCsvProfiles() => _request('csvProfiles');
  Future<void> saveCsvProfile(CsvMappingProfile profile) =>
      _request('csvProfileSave', {'profile': profile});
  Future<void> deleteCsvProfile(String id) =>
      _request('csvProfileDelete', {'id': id});
}

extension _CsvProfiles on _Database {
  void _migrateCsvProfilesSchema() => db.execute(
    'CREATE TABLE csv_mapping_profiles(id TEXT PRIMARY KEY,profile_json TEXT NOT NULL)',
  );
  List<CsvMappingProfile> _listCsvProfiles() {
    final rows = db.select(
      'SELECT id,profile_json FROM csv_mapping_profiles ORDER BY id LIMIT 101',
    );
    if (rows.length > 100)
      throw StateError('The CSV profile list exceeds its supported limit.');
    return rows.map((row) {
      final text = row['profile_json'] as String;
      if (text.length > 8192)
        throw const FormatException('A saved CSV profile is too large.');
      final profile = CsvMappingProfile.fromJson(jsonDecode(text));
      if (profile.id != row['id'])
        throw const FormatException(
          'A saved CSV profile identifier is inconsistent.',
        );
      return profile;
    }).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  Null _saveCsvProfile(CsvMappingProfile profile) => _atomic(() {
    profile.validate();
    final profiles = _listCsvProfiles();
    if (profile.id.isNotEmpty && !profiles.any((p) => p.id == profile.id))
      throw StateError('This CSV profile no longer exists.');
    if (profile.id.isEmpty && profiles.length >= 100)
      throw StateError('Keep at most 100 saved CSV mappings.');
    if (profiles.any(
      (p) =>
          p.id != profile.id &&
          p.name.toLowerCase() == profile.name.toLowerCase(),
    ))
      throw ArgumentError('Choose a different mapping profile name.');
    final id = profile.id.isEmpty ? _id() : profile.id;
    final data = {...profile.toJson(), 'id': id};
    db.execute(
      'INSERT INTO csv_mapping_profiles(id,profile_json) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET profile_json=excluded.profile_json',
      [id, jsonEncode(data)],
    );
    return null;
  });
  Null _deleteCsvProfile(String id) {
    db.execute('DELETE FROM csv_mapping_profiles WHERE id=?', [id]);
    return null;
  }
}
