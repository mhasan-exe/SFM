class UserModel {
  final String uid;
  final String name;
  final String email;
  final String role;
  final bool isAdmin;

  final int defaultUnits;
  final int fixtureUnits;

  final String? photoUrl;
  final String? bio;

  /// True for a temporary/placeholder teacher profile created by an admin
  /// (a stand-in for a not-yet-hired or not-yet-onboarded teacher, or a
  /// substitute holding a departed teacher's schedule). A temp profile has
  /// `role == 'teacher'` (so it still shows up in every existing
  /// teacher-picker used to build the weekly timetable) but can never
  /// actually be assigned/claim a cover fixture itself — see
  /// TempProfileService for the full lifecycle. Defaults to false so every
  /// existing user document (which has no such field) round-trips exactly
  /// as before.
  final bool isTemporary;

  UserModel({
    required this.uid,
    required this.name,
    required this.email,
    required this.role,
    required this.isAdmin,
    required this.defaultUnits,
    required this.fixtureUnits,
    this.photoUrl,
    this.bio,
    this.isTemporary = false,
  });

  Map<String, dynamic> toMap() {
    return {
      'uid': uid,
      'name': name,
      'email': email,
      'role': role,
      'isAdmin': isAdmin,
      'defaultUnits': defaultUnits,
      'fixtureUnits': fixtureUnits,
      'photoUrl': photoUrl,
      'bio': bio,
      'isTemporary': isTemporary,
    };
  }

  factory UserModel.fromMap(
    Map<String, dynamic> map,
  ) {
    return UserModel(
      uid: map['uid'] ?? '',
      name: map['name'] ?? '',
      email: map['email'] ?? '',
      role: map['role'] ?? 'teacher',
      isAdmin: map['isAdmin'] ?? false,
      defaultUnits: map['defaultUnits'] ?? 0,
      fixtureUnits: map['fixtureUnits'] ?? 0,
      photoUrl: map['photoUrl'],
      bio: map['bio'],
      isTemporary: map['isTemporary'] as bool? ?? false,
    );
  }
}
