import 'dart:convert';
import 'dart:typed_data';

class ProtoFileDescriptor {
  ProtoFileDescriptor(this.package, this.messages, this.enums, this.services);

  final String package;
  final List<ProtoMessageDescriptor> messages;
  final List<String> enums;
  final List<ProtoServiceDescriptor> services;
}

class ProtoMessageDescriptor {
  ProtoMessageDescriptor(
    this.name,
    this.fields,
    this.nested,
    this.enums,
    this.mapEntry,
  );

  final String name;
  final List<ProtoFieldDescriptor> fields;
  final List<ProtoMessageDescriptor> nested;
  final List<String> enums;
  final bool mapEntry;
}

class ProtoFieldDescriptor {
  ProtoFieldDescriptor(
    this.name,
    this.number,
    this.label,
    this.type,
    this.typeName,
    this.oneofIndex,
    this.hasOneofIndex,
    this.proto3Optional,
  );

  final String name;
  final int number;
  final int label;
  final int type;
  final String typeName;
  final int? oneofIndex;
  final bool hasOneofIndex;
  final bool proto3Optional;
}

class ProtoServiceDescriptor {
  ProtoServiceDescriptor(this.name, this.methods);

  final String name;
  final List<ProtoMethodDescriptor> methods;
}

class ProtoMethodDescriptor {
  ProtoMethodDescriptor(
    this.name,
    this.inputType,
    this.outputType,
    this.clientStreaming,
    this.serverStreaming,
  );

  final String name;
  final String inputType;
  final String outputType;
  final bool clientStreaming;
  final bool serverStreaming;
}

class ProtoDescriptorSet {
  ProtoDescriptorSet(this.files);

  final List<ProtoFileDescriptor> files;

  static ProtoDescriptorSet parse(List<int> bytes) {
    final reader = _Reader(bytes);
    final files = <ProtoFileDescriptor>[];
    while (!reader.done) {
      final tag = reader.tag();
      if (tag.number == 1 && tag.wire == 2) {
        files.add(_file(reader.message()));
      } else {
        reader.skip(tag.wire, tag.number);
      }
    }
    return ProtoDescriptorSet(files);
  }
}

ProtoFileDescriptor _file(Uint8List bytes) {
  final r = _Reader(bytes);
  var package = '';
  final messages = <ProtoMessageDescriptor>[];
  final enums = <String>[];
  final services = <ProtoServiceDescriptor>[];
  while (!r.done) {
    final t = r.tag();
    if (t.number == 2 && t.wire == 2) {
      package = r.string();
    } else if (t.number == 4 && t.wire == 2) {
      messages.add(_message(r.message()));
    } else if (t.number == 5 && t.wire == 2) {
      enums.add(_enum(r.message()));
    } else if (t.number == 6 && t.wire == 2) {
      services.add(_service(r.message()));
    } else {
      r.skip(t.wire, t.number);
    }
  }
  return ProtoFileDescriptor(package, messages, enums, services);
}

ProtoMessageDescriptor _message(Uint8List bytes) {
  final r = _Reader(bytes);
  var name = '';
  var mapEntry = false;
  final fields = <ProtoFieldDescriptor>[];
  final nested = <ProtoMessageDescriptor>[];
  final enums = <String>[];
  while (!r.done) {
    final t = r.tag();
    if (t.number == 1 && t.wire == 2) {
      name = r.string();
    } else if (t.number == 2 && t.wire == 2) {
      fields.add(_field(r.message()));
    } else if (t.number == 3 && t.wire == 2) {
      nested.add(_message(r.message()));
    } else if (t.number == 4 && t.wire == 2) {
      enums.add(_enum(r.message()));
    } else if (t.number == 7 && t.wire == 2) {
      mapEntry = _messageOptions(r.message());
    } else {
      r.skip(t.wire, t.number);
    }
  }
  return ProtoMessageDescriptor(name, fields, nested, enums, mapEntry);
}

ProtoFieldDescriptor _field(Uint8List bytes) {
  final r = _Reader(bytes);
  var name = '';
  var number = 0;
  var label = 1;
  var type = 0;
  var typeName = '';
  int? oneofIndex;
  var proto3Optional = false;
  while (!r.done) {
    final t = r.tag();
    if (t.wire == 2 && t.number == 1) {
      name = r.string();
    } else if (t.wire == 0 && t.number == 3) {
      number = r.intValue();
    } else if (t.wire == 0 && t.number == 4) {
      label = r.intValue();
    } else if (t.wire == 0 && t.number == 5) {
      type = r.intValue();
    } else if (t.wire == 2 && t.number == 6) {
      typeName = r.string();
    } else if (t.wire == 0 && t.number == 9) {
      oneofIndex = r.intValue();
    } else if (t.wire == 0 && t.number == 17) {
      proto3Optional = r.intValue() != 0;
    } else {
      r.skip(t.wire, t.number);
    }
  }
  return ProtoFieldDescriptor(
    name,
    number,
    label,
    type,
    typeName,
    oneofIndex,
    oneofIndex != null,
    proto3Optional,
  );
}

bool _messageOptions(Uint8List bytes) {
  final r = _Reader(bytes);
  while (!r.done) {
    final t = r.tag();
    if (t.number == 7 && t.wire == 0) return r.intValue() != 0;
    r.skip(t.wire, t.number);
  }
  return false;
}

String _enum(Uint8List bytes) {
  final r = _Reader(bytes);
  while (!r.done) {
    final t = r.tag();
    if (t.number == 1 && t.wire == 2) return r.string();
    r.skip(t.wire, t.number);
  }
  return '';
}

ProtoServiceDescriptor _service(Uint8List bytes) {
  final r = _Reader(bytes);
  var name = '';
  final methods = <ProtoMethodDescriptor>[];
  while (!r.done) {
    final t = r.tag();
    if (t.number == 1 && t.wire == 2) {
      name = r.string();
    } else if (t.number == 2 && t.wire == 2) {
      methods.add(_method(r.message()));
    } else {
      r.skip(t.wire, t.number);
    }
  }
  return ProtoServiceDescriptor(name, methods);
}

ProtoMethodDescriptor _method(Uint8List bytes) {
  final r = _Reader(bytes);
  var name = '';
  var input = '';
  var output = '';
  var clientStreaming = false;
  var serverStreaming = false;
  while (!r.done) {
    final t = r.tag();
    if (t.number == 1 && t.wire == 2) {
      name = r.string();
    } else if (t.number == 2 && t.wire == 2) {
      input = r.string();
    } else if (t.number == 3 && t.wire == 2) {
      output = r.string();
    } else if (t.number == 5 && t.wire == 0) {
      clientStreaming = r.intValue() != 0;
    } else if (t.number == 6 && t.wire == 0) {
      serverStreaming = r.intValue() != 0;
    } else {
      r.skip(t.wire, t.number);
    }
  }
  return ProtoMethodDescriptor(
    name,
    input,
    output,
    clientStreaming,
    serverStreaming,
  );
}

class _Reader {
  _Reader(List<int> bytes)
    : bytes = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final Uint8List bytes;
  var offset = 0;
  bool get done => offset == bytes.length;

  ({int number, int wire}) tag() {
    final value = varint();
    final number = (value >> 3).toInt();
    final wire = (value & BigInt.from(7)).toInt();
    if (number == 0 || wire > 5)
      throw const FormatException('Invalid descriptor tag');
    return (number: number, wire: wire);
  }

  BigInt varint() {
    var value = BigInt.zero;
    for (var shift = 0; shift < 70; shift += 7) {
      if (offset >= bytes.length)
        throw const FormatException('Truncated descriptor varint');
      final byte = bytes[offset++];
      if (shift == 63 && (byte & 0xfe) != 0)
        throw const FormatException('Descriptor varint overflow');
      value |= BigInt.from(byte & 0x7f) << shift;
      if ((byte & 0x80) == 0) return value;
    }
    throw const FormatException('Overlong descriptor varint');
  }

  int intValue() => varint().toInt();

  Uint8List message() {
    final length = intValue();
    if (length < 0 || offset + length > bytes.length)
      throw const FormatException('Truncated descriptor field');
    final value = Uint8List.sublistView(bytes, offset, offset + length);
    offset += length;
    return value;
  }

  String string() => utf8.decode(message());

  void skip(int wire, int number) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        _advance(8);
      case 2:
        _advance(intValue());
      case 3:
        while (!done) {
          final nested = tag();
          if (nested.wire == 4) {
            if (nested.number != number)
              throw const FormatException('Mismatched descriptor end group');
            return;
          }
          skip(nested.wire, nested.number);
        }
        throw const FormatException('Unterminated descriptor group');
      case 4:
        throw const FormatException('Unexpected descriptor end group');
      case 5:
        _advance(4);
      default:
        throw FormatException('Unsupported descriptor wire type $wire');
    }
  }

  void _advance(int count) {
    if (count < 0 || offset + count > bytes.length)
      throw const FormatException('Truncated descriptor field');
    offset += count;
  }
}
