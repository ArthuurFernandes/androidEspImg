// APP IMAGEM - envia uma foto para o display ESP32-2432S028R por Bluetooth (BLE)
// Funciona com o sketch cyd_imagem_ble.ino (nome Bluetooth: ESP32-CYD)
//
// Dependências (rode no Terminal do Android Studio, na pasta do projeto):
//   flutter pub add flutter_blue_plus:^1.35.2 image image_picker

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

const String kNomeEsp = 'ESP32-CYD';
final Guid kServico = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
final Guid kComando = Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e');
final Guid kDados = Guid('6e400004-b5a3-f393-e0a9-e50e24dcca9e');

const int kLarguraTela = 320;
const int kAlturaTela = 240;
const int kJpegMaximo = 48000; // o ESP aceita até 60000 bytes

void main() {
  runApp(const AppImagem());
}

class AppImagem extends StatelessWidget {
  const AppImagem({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Imagem ESP32',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
      home: const TelaImagem(),
    );
  }
}

class TelaImagem extends StatefulWidget {
  const TelaImagem({super.key});

  @override
  State<TelaImagem> createState() => _TelaImagemState();
}

class _TelaImagemState extends State<TelaImagem> {
  BluetoothDevice? _esp;
  BluetoothCharacteristic? _comando;
  BluetoothCharacteristic? _dados;
  StreamSubscription<BluetoothConnectionState>? _subConexao;

  String _status = 'Desconectado';
  bool _ocupado = false;

  Uint8List? _jpeg;
  bool _preparando = false;
  bool _enviando = false;
  double _progresso = 0;

  bool get _conectado => _comando != null && _dados != null;

  @override
  void dispose() {
    _subConexao?.cancel();
    _esp?.disconnect();
    super.dispose();
  }

  // ---------------- Bluetooth ----------------

  Future<void> _conectar() async {
    setState(() {
      _ocupado = true;
      _status = 'Ligando o Bluetooth...';
    });
    try {
      final esp = await procurarEsp(kNomeEsp, (texto) {
        if (mounted) setState(() => _status = texto);
      });

      setState(() => _status = 'Conectando...');
      await esp.connect(timeout: const Duration(seconds: 12));
      try {
        await esp.requestMtu(512); // pacotes maiores = envio mais rápido
      } catch (_) {}

      final servicos = await esp.discoverServices();
      BluetoothCharacteristic? comando;
      BluetoothCharacteristic? dados;
      for (final s in servicos) {
        if (s.uuid != kServico) continue;
        for (final c in s.characteristics) {
          if (c.uuid == kComando) comando = c;
          if (c.uuid == kDados) dados = c;
        }
      }
      if (comando == null || dados == null) {
        await esp.disconnect();
        throw 'O display não tem o serviço esperado. '
            'Confira se o sketch cyd_imagem_ble está gravado.';
      }

      await _subConexao?.cancel();
      _subConexao = esp.connectionState.listen((estado) {
        if (estado == BluetoothConnectionState.disconnected && mounted) {
          setState(() {
            _comando = null;
            _dados = null;
            _enviando = false;
            _status = 'Desconectado';
          });
        }
      });

      setState(() {
        _esp = esp;
        _comando = comando;
        _dados = dados;
        _status = 'Conectado a $kNomeEsp';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Erro: $e');
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _desconectar() async {
    await _esp?.disconnect();
  }

  // ---------------- Imagem ----------------

  Future<void> _escolherImagem() async {
    try {
      final XFile? arquivo =
      await ImagePicker().pickImage(source: ImageSource.gallery);
      if (arquivo == null) return;
      setState(() => _preparando = true);
      final Uint8List bytes = await arquivo.readAsBytes();
      // redimensiona e comprime fora da thread da interface
      final Uint8List? jpeg = await compute(prepararJpeg, bytes);
      if (!mounted) return;
      if (jpeg == null) {
        _aviso('Não consegui usar essa imagem. Tente outra.');
      } else {
        setState(() {
          _jpeg = jpeg;
          _progresso = 0;
        });
      }
    } catch (e) {
      _aviso('Erro ao abrir a imagem: $e');
    } finally {
      if (mounted) setState(() => _preparando = false);
    }
  }

  Future<void> _enviarImagem() async {
    final Uint8List? jpeg = _jpeg;
    final BluetoothCharacteristic? comando = _comando;
    final BluetoothCharacteristic? dados = _dados;
    final BluetoothDevice? esp = _esp;
    if (jpeg == null || comando == null || dados == null || esp == null) {
      return;
    }

    setState(() {
      _enviando = true;
      _progresso = 0;
    });
    try {
      // 1) avisa o ESP quantos bytes vão chegar
      await comando.write('IMG:${jpeg.length}'.codeUnits);

      // 2) manda o JPEG em pedaços que cabem em um pacote BLE
      final int mtu = esp.mtuNow;
      final int pedaco = (mtu - 3).clamp(20, 500).toInt();
      for (int i = 0; i < jpeg.length; i += pedaco) {
        final int fim = min<int>(i + pedaco, jpeg.length);
        await dados.write(jpeg.sublist(i, fim));
        if (!mounted) return;
        setState(() => _progresso = fim / jpeg.length);
      }
      _aviso('Imagem enviada (${(jpeg.length / 1024).toStringAsFixed(1)} KB).');
    } catch (e) {
      _aviso('Erro no envio: $e');
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  void _aviso(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(texto)));
  }

  // ---------------- Interface ----------------

  @override
  Widget build(BuildContext context) {
    final Uint8List? jpeg = _jpeg;
    return Scaffold(
      appBar: AppBar(title: const Text('Imagem ESP32')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: Icon(
                _conectado
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth_disabled,
                color: _conectado ? Colors.green : Colors.grey,
              ),
              title: Text(_status),
              trailing: _ocupado
                  ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2))
                  : FilledButton(
                onPressed: _conectado ? _desconectar : _conectar,
                child: Text(_conectado ? 'Desconectar' : 'Conectar'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          // prévia exata do que vai aparecer no display
          AspectRatio(
            aspectRatio: kLarguraTela / kAlturaTela,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(12),
              ),
              clipBehavior: Clip.antiAlias,
              child: _preparando
                  ? const Center(child: CircularProgressIndicator())
                  : jpeg == null
                  ? const Center(
                  child: Text('Nenhuma imagem escolhida',
                      style: TextStyle(color: Colors.white54)))
                  : Image.memory(jpeg,
                  fit: BoxFit.cover, gaplessPlayback: true),
            ),
          ),
          if (jpeg != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '$kLarguraTela x $kAlturaTela  •  '
                    '${(jpeg.length / 1024).toStringAsFixed(1)} KB',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 12),
          if (_enviando) ...[
            LinearProgressIndicator(value: _progresso),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _enviando || _preparando ? null : _escolherImagem,
                  icon: const Icon(Icons.photo_library),
                  label: const Text('Escolher'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed:
                  jpeg == null || !_conectado || _enviando || _preparando
                      ? null
                      : _enviarImagem,
                  icon: const Icon(Icons.send),
                  label: Text(_enviando
                      ? '${(_progresso * 100).round()}%'
                      : 'Enviar'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// Liga o Bluetooth (se precisar) e procura o ESP32 pelo nome.
Future<BluetoothDevice> procurarEsp(
    String nome, void Function(String) status) async {
  if (await FlutterBluePlus.isSupported == false) {
    throw 'Este celular não suporta Bluetooth LE.';
  }
  try {
    await FlutterBluePlus.turnOn(); // pede para ligar, se estiver desligado
  } catch (_) {}
  try {
    await FlutterBluePlus.adapterState
        .where((s) => s == BluetoothAdapterState.on)
        .first
        .timeout(const Duration(seconds: 10));
  } on TimeoutException {
    throw 'Ligue o Bluetooth do celular.';
  }

  status('Procurando $nome...');
  final achou = Completer<BluetoothDevice>();
  final sub = FlutterBluePlus.scanResults.listen((lista) {
    for (final r in lista) {
      if (!achou.isCompleted) achou.complete(r.device);
    }
  });
  try {
    await FlutterBluePlus.startScan(
        withNames: [nome], timeout: const Duration(seconds: 10));
    return await achou.future.timeout(const Duration(seconds: 10));
  } on TimeoutException {
    throw '$nome não encontrado. O display está ligado e perto?';
  } finally {
    await sub.cancel();
    await FlutterBluePlus.stopScan();
  }
}

// Roda em segundo plano (compute): deixa a foto em 320x240 e comprime em JPEG.
Uint8List? prepararJpeg(Uint8List bytes) {
  final img.Image? original = img.decodeImage(bytes);
  if (original == null) return null;

  img.Image imagem = img.bakeOrientation(original); // respeita a rotação

  // ajusta até cobrir a tela inteira e corta o que sobrar, pelo centro
  final double escala =
  max(kLarguraTela / imagem.width, kAlturaTela / imagem.height);
  final int largura = max((imagem.width * escala).ceil(), kLarguraTela);
  final int altura = max((imagem.height * escala).ceil(), kAlturaTela);
  imagem = img.copyResize(imagem,
      width: largura,
      height: altura,
      interpolation: img.Interpolation.average);
  imagem = img.copyCrop(imagem,
      x: (largura - kLarguraTela) ~/ 2,
      y: (altura - kAlturaTela) ~/ 2,
      width: kLarguraTela,
      height: kAlturaTela);

  // baixa a qualidade até caber na memória do ESP32
  Uint8List jpeg = img.encodeJpg(imagem, quality: 85);
  for (final int qualidade in [70, 55, 40, 25]) {
    if (jpeg.length <= kJpegMaximo) break;
    jpeg = img.encodeJpg(imagem, quality: qualidade);
  }
  return jpeg.length <= kJpegMaximo ? jpeg : null;
}