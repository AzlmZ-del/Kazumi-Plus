import 'dart:convert';
import 'dart:typed_data';

import 'descriptor.pb.dart';

/// Dynamic protobuf messages described by a standard FileDescriptorSet.
/// This codec is site-independent: the schema supplies all field numbers and
/// types, while callers supply named values. It handles unary RPC messages
/// with scalar, enum, message and repeated fields in proto3 (no oneof/maps).
class ProtoSchema {
  ProtoSchema._(this._methods);
  final Map<String, _RpcMethod> _methods;
  static final Map<String, ProtoSchema> _cache = {};

  static ProtoSchema fromDescriptorSet(
    List<int> bytes, {
    String cacheKey = '',
  }) {
    if (cacheKey.isNotEmpty && _cache[cacheKey] != null)
      return _cache[cacheKey]!;
    final FileDescriptorSet files;
    try {
      files = FileDescriptorSet.fromBuffer(bytes);
    } catch (error) {
      throw FormatException('描述符集无效: $error');
    }
    if (files.file.isEmpty) throw const FormatException('描述符集不包含 proto 文件');
    final schema = _SchemaBuilder().build(files);
    if (cacheKey.isNotEmpty) _cache[cacheKey] = schema;
    return schema;
  }

  Uint8List encodeRequest(String rpcMethod, Map<String, Object?> values) {
    final input = _method(rpcMethod).input;
    final out = BytesBuilder(copy: false);
    for (final entry in values.entries) {
      final value = entry.value;
      if (value == null) continue;
      final field = input.byName[entry.key];
      if (field == null)
        throw FormatException('${input.name} 没有字段 ${entry.key}');
      if (field.repeated) {
        if (value is! List)
          throw FormatException('${input.name}.${field.name} 需要数组');
        for (final item in value) {
          if (item != null) out.add(field.encode(item as Object));
        }
      } else {
        out.add(field.encode(value));
      }
    }
    return out.takeBytes();
  }

  Map<String, Object?> decodeResponse(String rpcMethod, List<int> bytes) {
    final output = _method(rpcMethod).output;
    try {
      return output.decode(_WireReader(bytes), output.name);
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('protobuf 解码失败 (${output.name}): $error');
    }
  }

  _RpcMethod _method(String path) {
    final match = RegExp(
      r'^/([A-Za-z_][\w.]*)/([A-Za-z_]\w*)$',
    ).firstMatch(path);
    if (match == null) throw FormatException('无效的 gRPC 方法路径 $path');
    final method = _methods['${match[1]}.${match[2]}'];
    if (method == null) throw FormatException('描述符中没有一元方法 $path');
    return method;
  }
}

class _RpcMethod {
  const _RpcMethod(this.input, this.output);
  final _MessageDef input;
  final _MessageDef output;
}

class _MessageDef {
  _MessageDef(this.name, this.descriptor, this.types);
  final String name;
  final DescriptorProto descriptor;
  final _TypeIndex types;
  final Map<String, _FieldDef> byName = {};
  final Map<int, _FieldDef> byNumber = {};

  Map<String, Object?> decode(_WireReader input, String path) {
    final out = <String, Object?>{};
    for (final field in byNumber.values) {
      if (field.repeated) out[field.name] = <Object?>[];
    }
    while (!input.done) {
      final tag = input.uint64();
      final number = (tag >> 3).toInt();
      final wire = (tag & BigInt.from(7)).toInt();
      if (number <= 0 || wire > 5)
        throw FormatException('无效的 protobuf tag at $path');
      final field = byNumber[number];
      if (field == null || !field.accepts(wire)) {
        final before = input.offset;
        try {
          input.skip(wire, number);
        } on FormatException catch (error) {
          throw FormatException(
            'protobuf 忽略字段失败 $path.#$number wire=$wire offset=$before length=${input.length}: ${error.message}',
          );
        }
        continue;
      }
      if (field.packed(wire)) {
        final packed = _WireReader(input.bytes());
        while (!packed.done) {
          final value = field.decode(packed, field.wire);
          if (value != null) (out[field.name] as List).add(value);
        }
      } else {
        final before = input.offset;
        try {
          final value = field.decode(input, wire);
          if (field.repeated) {
            if (value != null) (out[field.name] as List).add(value);
          } else if (value != null || field.explicitPresence) {
            out[field.name] = value;
          }
        } on FormatException catch (error) {
          throw FormatException(
            'protobuf 解码失败 $path.#$number wire=$wire offset=$before length=${input.length}: ${error.message}',
          );
        }
      }
    }
    for (final field in byNumber.values) {
      if (field.explicitPresence && !out.containsKey(field.name))
        out[field.name] = null;
      if (!field.repeated && !out.containsKey(field.name))
        out[field.name] = field.defaultJson;
    }
    return out;
  }
}

class _FieldDef {
  _FieldDef(this.parent, this.field);
  final _MessageDef parent;
  final FieldDescriptorProto field;
  String get name => field.name;
  int get number => field.number;
  bool get repeated => field.label == FieldDescriptorProto_Label.LABEL_REPEATED;
  bool get isMessage => field.type == FieldDescriptorProto_Type.TYPE_MESSAGE;
  bool get is64Bit => const {
    FieldDescriptorProto_Type.TYPE_INT64,
    FieldDescriptorProto_Type.TYPE_UINT64,
    FieldDescriptorProto_Type.TYPE_SINT64,
    FieldDescriptorProto_Type.TYPE_FIXED64,
    FieldDescriptorProto_Type.TYPE_SFIXED64,
  }.contains(field.type);
  bool get isUnsigned => const {
    FieldDescriptorProto_Type.TYPE_UINT64,
    FieldDescriptorProto_Type.TYPE_FIXED64,
    FieldDescriptorProto_Type.TYPE_UINT32,
    FieldDescriptorProto_Type.TYPE_FIXED32,
  }.contains(field.type);
  bool get explicitPresence =>
      isMessage || (field.hasProto3Optional() && field.proto3Optional);
  _MessageDef get messageType =>
      parent.types.messages[_normalize(field.typeName)] ??
      (throw FormatException('未解析消息类型 ${field.typeName}'));
  static String _normalize(String name) =>
      name.startsWith('.') ? name.substring(1) : name;

  bool get packable =>
      !isMessage &&
      !const {
        FieldDescriptorProto_Type.TYPE_STRING,
        FieldDescriptorProto_Type.TYPE_BYTES,
      }.contains(field.type);
  bool packed(int wire) => wire == 2 && repeated && packable;
  bool accepts(int wire) {
    if (field.type == FieldDescriptorProto_Type.TYPE_MESSAGE ||
        field.type == FieldDescriptorProto_Type.TYPE_STRING ||
        field.type == FieldDescriptorProto_Type.TYPE_BYTES)
      return wire == 2;
    if (field.type == FieldDescriptorProto_Type.TYPE_DOUBLE ||
        field.type == FieldDescriptorProto_Type.TYPE_FIXED64 ||
        field.type == FieldDescriptorProto_Type.TYPE_SFIXED64)
      return wire == 1;
    if (field.type == FieldDescriptorProto_Type.TYPE_FLOAT ||
        field.type == FieldDescriptorProto_Type.TYPE_FIXED32 ||
        field.type == FieldDescriptorProto_Type.TYPE_SFIXED32)
      return wire == 5;
    return wire == 0 || (wire == 2 && repeated && packable);
  }

  int get wire => accepts(0)
      ? 0
      : accepts(1)
      ? 1
      : accepts(5)
      ? 5
      : 2;

  Object? get defaultJson {
    final numeric =
        !isMessage && field.type != FieldDescriptorProto_Type.TYPE_BOOL;
    if (!numeric)
      return switch (field.type) {
        FieldDescriptorProto_Type.TYPE_BOOL => false,
        FieldDescriptorProto_Type.TYPE_STRING => '',
        FieldDescriptorProto_Type.TYPE_BYTES => <int>[],
        _ => null,
      };
    if (field.type == FieldDescriptorProto_Type.TYPE_FLOAT ||
        field.type == FieldDescriptorProto_Type.TYPE_DOUBLE)
      return 0.0;
    return 0;
  }

  List<int> encode(Object value) {
    final out = BytesBuilder(copy: false);
    final type = field.type;
    if (isMessage) {
      if (value is! Map) throw FormatException('${parent.name}.$name 需要命名字段对象');
      final nested = BytesBuilder(copy: false);
      for (final entry in value.entries) {
        final v = entry.value;
        if (v == null) continue;
        final f = messageType.byName[entry.key];
        if (f == null)
          throw FormatException('${messageType.name} 没有字段 ${entry.key}');
        if (f.repeated) {
          if (v is! List)
            throw FormatException('${messageType.name}.${f.name} 需要数组');
          for (final item in v) {
            if (item != null) nested.add(f.encode(item as Object));
          }
        } else {
          nested.add(f.encode(v as Object));
        }
      }
      return _delimited(number, nested.takeBytes());
    }
    switch (type) {
      case FieldDescriptorProto_Type.TYPE_BOOL:
        if (value is! bool) throw FormatException('${parent.name}.$name 需要布尔值');
        return _varintField(number, BigInt.from(value ? 1 : 0));
      case FieldDescriptorProto_Type.TYPE_STRING:
        if (value is! String)
          throw FormatException('${parent.name}.$name 需要字符串');
        return _delimited(number, utf8.encode(value));
      case FieldDescriptorProto_Type.TYPE_BYTES:
        if (value is String) return _delimited(number, utf8.encode(value));
        if (value is List<int>) return _delimited(number, value);
        throw FormatException('${parent.name}.$name 需要 bytes 或字符串');
      case FieldDescriptorProto_Type.TYPE_FLOAT:
      case FieldDescriptorProto_Type.TYPE_DOUBLE:
        if (value is! num) throw FormatException('${parent.name}.$name 需要数字');
        final b = ByteData(
          type == FieldDescriptorProto_Type.TYPE_FLOAT ? 4 : 8,
        );
        if (type == FieldDescriptorProto_Type.TYPE_FLOAT) {
          b.setFloat32(0, value.toDouble(), Endian.little);
          out.add(_tag(number, 5));
        } else {
          b.setFloat64(0, value.toDouble(), Endian.little);
          out.add(_tag(number, 1));
        }
        out.add(b.buffer.asUint8List());
        return out.takeBytes();
      case FieldDescriptorProto_Type.TYPE_FIXED32:
      case FieldDescriptorProto_Type.TYPE_SFIXED32:
        final big = _integer(value);
        if (type == FieldDescriptorProto_Type.TYPE_FIXED32) {
          if (big.isNegative || big > BigInt.from(0xffffffff))
            throw FormatException('${parent.name}.$name 超出 uint32 范围');
        } else if (big < BigInt.from(-2147483648) ||
            big > BigInt.from(2147483647)) {
          throw FormatException('${parent.name}.$name 超出 sfixed32 范围');
        }
        out.add(_tag(number, 5));
        final bits = big.toSigned(32).toUnsigned(32);
        for (var i = 0; i < 4; i++) {
          out.addByte((bits >> (i * 8) & BigInt.from(0xff)).toInt());
        }
        return out.takeBytes();
      case FieldDescriptorProto_Type.TYPE_FIXED64:
      case FieldDescriptorProto_Type.TYPE_SFIXED64:
        final big = _integer(value);
        final unsigned = type == FieldDescriptorProto_Type.TYPE_FIXED64;
        if (big <
                (unsigned ? BigInt.zero : BigInt.from(-9223372036854775808)) ||
            big >
                BigInt.parse(
                  unsigned ? '18446744073709551615' : '9223372036854775807',
                )) {
          throw FormatException('${parent.name}.$name 超出 64 位范围');
        }
        out.add(_tag(number, 1));
        final bits = unsigned ? big : big.toUnsigned(64);
        for (var i = 0; i < 8; i++) {
          out.addByte((bits >> (i * 8) & BigInt.from(0xff)).toInt());
        }
        return out.takeBytes();
      default:
        final big = _integer(value);
        final bits = _varintValue(big, type);
        out.add(_tag(number, 0));
        // Negative int32/enum values are sign-extended to 10 bytes, while
        // sint32 uses its 32-bit zigzag representation; int64 uses 64-bit two's complement.
        out.add(_unsignedVarint(bits));
        return out.takeBytes();
    }
  }

  BigInt _varintValue(BigInt n, FieldDescriptorProto_Type type) {
    switch (type) {
      case FieldDescriptorProto_Type.TYPE_INT32:
        if (n < BigInt.from(-2147483648) || n > BigInt.from(2147483647))
          throw FormatException('${parent.name}.$name 超出 int32 范围');
        return n.toSigned(64).toUnsigned(64);
      case FieldDescriptorProto_Type.TYPE_INT64:
        if (n < BigInt.from(-9223372036854775808) ||
            n > BigInt.from(9223372036854775807))
          throw FormatException('${parent.name}.$name 超出 int64 范围');
        return n.toSigned(64).toUnsigned(64);
      case FieldDescriptorProto_Type.TYPE_UINT32:
        if (n.isNegative || n > BigInt.from(0xffffffff))
          throw FormatException('${parent.name}.$name 超出 uint32 范围');
        return n;
      case FieldDescriptorProto_Type.TYPE_UINT64:
        if (n.isNegative || n > BigInt.parse('18446744073709551615'))
          throw FormatException('${parent.name}.$name 超出 uint64 范围');
        return n;
      case FieldDescriptorProto_Type.TYPE_SINT32:
        if (n < BigInt.from(-2147483648) || n > BigInt.from(2147483647))
          throw FormatException('${parent.name}.$name 超出 sint32 范围');
        final z = (n << 1) ^ (n >> 31);
        return z & BigInt.from(0xffffffff);
      case FieldDescriptorProto_Type.TYPE_SINT64:
        if (n < BigInt.from(-9223372036854775808) ||
            n > BigInt.from(9223372036854775807))
          throw FormatException('${parent.name}.$name 超出 sint64 范围');
        final z = (n << 1) ^ (n >> 63);
        return z & BigInt.parse('18446744073709551615');
      case FieldDescriptorProto_Type.TYPE_ENUM:
        if (n < BigInt.from(-2147483648) || n > BigInt.from(4294967295))
          throw FormatException('${parent.name}.$name 超出 enum 范围');
        return n.toSigned(64).toUnsigned(64);
      default:
        throw FormatException('不支持的 protobuf 字段类型 $type');
    }
  }

  BigInt _integer(Object value) {
    if (value is int) return BigInt.from(value);
    if (value is String && RegExp(r'^-?[0-9]+$').hasMatch(value))
      return BigInt.parse(value);
    throw FormatException('${parent.name}.$name 需要整数');
  }

  Object? decode(_WireReader input, int wire) {
    final type = field.type;
    switch (type) {
      case FieldDescriptorProto_Type.TYPE_MESSAGE:
        return messageType.decode(
          _WireReader(input.bytes()),
          '${parent.name}.$name',
        );
      case FieldDescriptorProto_Type.TYPE_BOOL:
        return input.uint64() != BigInt.zero;
      case FieldDescriptorProto_Type.TYPE_STRING:
        try {
          return utf8.decode(input.bytes());
        } on FormatException {
          throw FormatException(
            '无效的 protobuf UTF-8 字符串 at ${parent.name}.$name',
          );
        }
      case FieldDescriptorProto_Type.TYPE_BYTES:
        return input.bytes();
      case FieldDescriptorProto_Type.TYPE_FLOAT:
        final v = input.float32();
        return v.isFinite ? v : null;
      case FieldDescriptorProto_Type.TYPE_DOUBLE:
        final v = input.float64();
        return v.isFinite ? v : null;
      case FieldDescriptorProto_Type.TYPE_FIXED32:
        return input.uint32();
      case FieldDescriptorProto_Type.TYPE_SFIXED32:
        return input.int32();
      case FieldDescriptorProto_Type.TYPE_FIXED64:
        return _json64(input.uint64());
      case FieldDescriptorProto_Type.TYPE_SFIXED64:
        return _json64(_signed64(input.uint64()));
      case FieldDescriptorProto_Type.TYPE_INT32:
      case FieldDescriptorProto_Type.TYPE_ENUM:
        return input.int32();
      case FieldDescriptorProto_Type.TYPE_UINT32:
        return input.uint32();
      case FieldDescriptorProto_Type.TYPE_SINT32:
        final raw = input.uint64() & BigInt.from(0xffffffff);
        return (raw >> 1 ^ -(raw & BigInt.one)).toSigned(32).toInt();
      case FieldDescriptorProto_Type.TYPE_INT64:
        return _json64(_signed64(input.uint64()));
      case FieldDescriptorProto_Type.TYPE_UINT64:
        return _json64(input.uint64());
      case FieldDescriptorProto_Type.TYPE_SINT64:
        return _json64(_signed64(input.uint64()));
      default:
        throw FormatException(
          '不支持的 protobuf 字段类型 $type at ${parent.name}.$name',
        );
    }
  }

  static BigInt _signed64(BigInt raw) {
    final masked = raw.toUnsigned(64);
    return masked >= BigInt.parse('9223372036854775808')
        ? masked - BigInt.parse('18446744073709551616')
        : masked;
  }

  static Object _json64(BigInt value) =>
      value >= BigInt.from(-9007199254740992) &&
          value <= BigInt.from(9007199254740992)
      ? value.toInt()
      : value.toString();

  static Uint8List _varintField(int number, BigInt value) =>
      Uint8List.fromList([..._tag(number, 0), ..._unsignedVarint(value)]);
  static List<int> _delimited(int number, List<int> value) => [
    ..._tag(number, 2),
    ..._unsignedVarint(BigInt.from(value.length)),
    ...value,
  ];
  static List<int> _tag(int number, int wire) =>
      _unsignedVarint(BigInt.from((number << 3) | wire));
  static List<int> _unsignedVarint(BigInt value) {
    if (value.isNegative) throw ArgumentError('varint must be unsigned');
    final out = <int>[];
    while (value >= BigInt.from(0x80)) {
      out.add((value & BigInt.from(0x7f)).toInt() | 0x80);
      value >>= 7;
    }
    out.add(value.toInt());
    return out;
  }
}

class _TypeIndex {
  final Map<String, _MessageDef> messages = {};
  final Map<String, Map<int, String>> enums = {};
  _MessageDef resolve(String path, _SchemaBuilder builder) {
    final cached = messages[path];
    if (cached != null) return cached;
    final source = builder.descriptors[path];
    if (source == null) throw FormatException('描述符缺少消息类型 $path');
    if (source.options.mapEntry)
      throw FormatException('暂不支持 protobuf map 类型 $path');
    final message = _MessageDef(path, source, this);
    messages[path] = message;
    for (final field in source.field) {
      if (field.hasOneofIndex() &&
          !(field.hasProto3Optional() && field.proto3Optional))
        throw FormatException('暂不支持 protobuf oneof 字段 $path.${field.name}');
      if (field.type == FieldDescriptorProto_Type.TYPE_GROUP)
        throw FormatException('暂不支持 protobuf group 字段 $path.${field.name}');
      final def = _FieldDef(message, field);
      if (field.type == FieldDescriptorProto_Type.TYPE_MESSAGE) {
        resolve(_FieldDef._normalize(field.typeName), builder);
      }
      if (field.type == FieldDescriptorProto_Type.TYPE_ENUM &&
          !enums.containsKey(_FieldDef._normalize(field.typeName)))
        throw FormatException('缺少 protobuf 枚举 ${field.typeName}');
      if (message.byNumber.containsKey(def.number))
        throw FormatException('protobuf 字段编号重复 $path.${def.name}');
      message.byName[def.name] = def;
      message.byNumber[def.number] = def;
    }
    return message;
  }
}

class _SchemaBuilder {
  final Map<String, DescriptorProto> descriptors = {};
  final Map<String, Map<int, String>> enumDescriptors = {};
  ProtoSchema build(FileDescriptorSet set) {
    final rawMethods = <String, _RawMethod>{};
    for (final file in set.file) {
      final prefix = file.package.isEmpty ? '' : '${file.package}.';
      void add(String path, DescriptorProto message) {
        descriptors[path] = message;
        for (final e in message.enumType)
          enumDescriptors['$path.${e.name}'] = {
            for (final v in e.value) v.number: v.name,
          };
        for (final nested in message.nestedType)
          add('$path.${nested.name}', nested);
      }

      for (final e in file.enumType)
        enumDescriptors['$prefix${e.name}'] = {
          for (final v in e.value) v.number: v.name,
        };
      for (final m in file.messageType) add('$prefix${m.name}', m);
      for (final s in file.service) {
        for (final method in s.method) {
          if (method.clientStreaming || method.serverStreaming) continue;
          rawMethods['$prefix${s.name}.${method.name}'] = _RawMethod(
            method.inputType,
            method.outputType,
          );
        }
      }
    }
    final types = _TypeIndex()..enums.addAll(enumDescriptors);
    for (final path in [...descriptors.keys]) types.resolve(path, this);
    final methods = <String, _RpcMethod>{};
    for (final entry in rawMethods.entries) {
      final input = types.messages[_FieldDef._normalize(entry.value.input)];
      final output = types.messages[_FieldDef._normalize(entry.value.output)];
      if (input != null && output != null)
        methods[entry.key] = _RpcMethod(input, output);
    }
    return ProtoSchema._(methods);
  }
}

class _RawMethod {
  const _RawMethod(this.input, this.output);
  final String input;
  final String output;
}

class _WireReader {
  _WireReader(List<int> bytes)
    : _bytes = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final Uint8List _bytes;
  var _offset = 0;
  int get offset => _offset;
  int get length => _bytes.length;
  bool get done => _offset >= _bytes.length;

  BigInt uint64() {
    var value = BigInt.zero;
    for (var shift = 0; shift < 70; shift += 7) {
      if (_offset >= _bytes.length)
        throw const FormatException('截断的 protobuf varint');
      final byte = _bytes[_offset++];
      if (shift == 63 && (byte & 0xfe) != 0)
        throw const FormatException('protobuf varint 超出 64 位');
      value |= BigInt.from(byte & 0x7f) << shift;
      if ((byte & 0x80) == 0) return value & BigInt.parse('18446744073709551615');
    }
    throw const FormatException('过长的 protobuf varint');
  }

  int uint32() => (uint64() & BigInt.from(0xffffffff)).toInt();
  int int32() =>
      (uint64() & BigInt.from(0xffffffff)).toUnsigned(32).toSigned(32).toInt();
  int fixed32() => _fixedValue(4, false);
  int sfixed32() => _fixedValue(4, true);
  int _fixedValue(int width, bool signed) {
    final b = _fixedBytes(width);
    var value = 0;
    for (var i = width - 1; i >= 0; i--) value = (value << 8) | b[i];
    return signed && width == 4 && value >= 0x80000000
        ? value - 0x100000000
        : value;
  }

  double float32() => _floatFromBytes(_fixedBytes(4), false);
  double float64() => _floatFromBytes(_fixedBytes(8), true);
  double _floatFromBytes(List<int> b, bool isDouble) {
    final data = ByteData(isDouble ? 8 : 4);
    for (var i = 0; i < b.length; i++) data.setUint8(i, b[i]);
    return isDouble
        ? data.getFloat64(0, Endian.little)
        : data.getFloat32(0, Endian.little);
  }

  Uint8List _fixedBytes(int count) {
    if (_offset + count > _bytes.length)
      throw const FormatException('截断的 protobuf 固定长度字段');
    final result = Uint8List.fromList(_bytes.sublist(_offset, _offset + count));
    _offset += count;
    return result;
  }

  int _bytesLength() {
    final n = int32();
    if (n < 0 || _offset + n > _bytes.length)
      throw const FormatException('截断的 protobuf 长度字段');
    return n;
  }

  Uint8List bytes() {
    final n = _bytesLength();
    final b = Uint8List.fromList(_bytes.sublist(_offset, _offset + n));
    _offset += n;
    return b;
  }

  void skip(int wire, int number) {
    switch (wire) {
      case 0:
        uint64();
      case 1:
        _fixedBytes(8);
      case 2:
        // Keep the length prefix advance before skipping the payload itself.
        final payloadLength = _bytesLength();
        _offset += payloadLength;
      case 3:
        while (!done && !_consumeEndGroup(number)) {
          final tag = uint64();
          skip((tag & BigInt.from(7)).toInt(), (tag >> 3).toInt());
        }
      case 4:
        throw const FormatException('意外的 protobuf end-group');
      case 5:
        _fixedBytes(4);
      default:
        throw FormatException('不支持的 protobuf wire 类型 $wire');
    }
  }

  bool _consumeEndGroup(int number) {
    final saved = _offset;
    final tag = uint64();
    if ((tag & BigInt.from(7)).toInt() == 4)
      return (tag >> 3).toInt() == number;
    _offset = saved;
    return false;
  }
}
