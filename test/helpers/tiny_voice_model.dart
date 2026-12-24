// Un « Demucs » minuscule, aux mêmes entrées et sorties que le vrai : pour
// lui, la voix est un quart de ce qu'il entend.
import 'dart:convert';
import 'dart:typed_data';

final Uint8List tinyVoiceModel = base64.decode(
  'CAk6uwIKGAoDbWl4CgJheBICbTEiCVVuc3F1ZWV6ZQoRCgJtMQoBcRIDd2F2IgNNdWwKGAoD'
  'bWFnCgJheBICczEiCVVuc3F1ZWV6ZQoSCgJzMQoBehIEc3BlYyIDTXVsEgFnKh8IAQgECAEI'
  'ARABQgFxShAAAAAAAAAAAAAAAAAAAIA+KiEIAQgECAEIAQgBEAFCAXpKEAAAAAAAAAAAAAAA'
  'AAAAAAAqEggBEAdCAmF4SggBAAAAAAAAAFobCgNtaXgSFAoSCAESDgoCCAEKAggCCgQIrP8U'
  'Wh8KA21hZxIYChYIARISCgIIAQoCCAQKAwiAEAoDCNACYiQKBHNwZWMSHAoaCAESFgoCCAEK'
  'AggECgIIBAoDCIAQCgMI0AJiHwoDd2F2EhgKFggBEhIKAggBCgIIBAoCCAIKBAis/xRCBAoA'
  'EBE=',
);
