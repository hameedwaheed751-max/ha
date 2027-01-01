/// دمج الاسم والهاتف عند مزامنة مشتركين من مصدر لا يستقبل تعديل التطبيق
/// (إيرثلنك، فايبر اكس): تعديل الوكيل في التطبيق يبقى ما لم يتغير الحقل في
/// المصدر نفسه منذ آخر مزامنة.
library;

/// مفاتيح آخر قيمة جاءت من المصدر، تُحفظ داخل sasData.
const String syncedNameKey = '_syncedName';
const String syncedPhoneKey = '_syncedPhone';

String syncedField({
  required String local,
  required String remote,
  required String? lastRemote,
}) {
  final r = remote.trim();
  if (r.isEmpty) return local;
  if (lastRemote == null) return local.trim().isEmpty ? r : local;
  return r != lastRemote.trim() ? r : local;
}

String? _stored(Map<String, dynamic> data, String key) {
  final v = data[key];
  return v is String ? v : null;
}

/// يطبّق الاسم والهاتف من المصدر على المشترك، ويضيف إلى [nextSasData] آخر
/// قيمة للمصدر لتُقارن في المزامنة التالية.
({String name, String phone}) mergeSyncedContact({
  required String localName,
  required String localPhone,
  required Map<String, dynamic> previousSasData,
  required String remoteName,
  required String remotePhone,
  required Map<String, dynamic> nextSasData,
}) {
  final lastName = _stored(previousSasData, syncedNameKey);
  final lastPhone = _stored(previousSasData, syncedPhoneKey);
  final name = syncedField(
    local: localName,
    remote: remoteName,
    lastRemote: lastName,
  );
  final phone = syncedField(
    local: localPhone,
    remote: remotePhone,
    lastRemote: lastPhone,
  );
  // المصدر الفارغ لا يمحو المرجع: يبقى آخر ما عُرف عنه.
  nextSasData[syncedNameKey] = remoteName.trim().isEmpty
      ? (lastName ?? '')
      : remoteName.trim();
  nextSasData[syncedPhoneKey] = remotePhone.trim().isEmpty
      ? (lastPhone ?? '')
      : remotePhone.trim();
  return (name: name, phone: phone);
}
