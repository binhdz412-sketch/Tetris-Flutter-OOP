import 'dart:async';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; // LogicalKeyboardKey
import 'package:flutter/scheduler.dart'; // Ticker (cho AnimationController)
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:audioplayers/audioplayers.dart';

// Score Model
class GameScore {
  final int score;
  final String playerName;
  final DateTime date;

  GameScore({required this.score, required this.playerName, required this.date});

  Map<String, dynamic> toJson() => {
        'score': score,
        'playerName': playerName,
        'date': date.toIso8601String(),
      };

  factory GameScore.fromJson(Map<String, dynamic> json) {
    return GameScore(
      score: json['score'] as int,
      playerName: json['playerName'] as String,
      date: DateTime.parse(json['date'] as String),
    );
  }
}

void main() {
  runApp(const TetrisApp());
}

// ---------- App ----------
class TetrisApp extends StatelessWidget {
  const TetrisApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tetris Flutter Full FX',
      theme: ThemeData.dark(useMaterial3: false),
      home: const TetrisPage(),
      debugShowCheckedModeBanner: false,
    );
  }
}

// ---------- Config ----------
const int cols = 10;
const int rows = 20;
const int initialTickMs = 800;
const int minTickMs = 60;
const int speedStepPerLevel = 70; // giảm tick theo mỗi level
const int linesPerLevel = 10; // số dòng cần để lên level
const double cellPadding = 1.5;

// scoring
const Map<int, int> baseScore = {
  1: 100,
  2: 300,
  3: 700,
  4: 2000, // Tetris
};
const int rowUniformBonus = 250; // per uniform row
const int fourRowsSameColorExtra = 1000; // extra if clearing 4 rows all same color

// shape templates
final Map<String, List<List<int>>> shapeTemplates = {
  'I': [
    [1, 1, 1, 1]
  ],
  'O': [
    [1, 1],
    [1, 1]
  ],
  'T': [
    [0, 1, 0],
    [1, 1, 1]
  ],
  'S': [
    [0, 1, 1],
    [1, 1, 0]
  ],
  'Z': [
    [1, 1, 0],
    [0, 1, 1]
  ],
  'J': [
    [1, 0, 0],
    [1, 1, 1]
  ],
  'L': [
    [0, 0, 1],
    [1, 1, 1]
  ],
};

Color randomColor(Random r) {
  int rC = 70 + r.nextInt(180);
  int gC = 70 + r.nextInt(180);
  int bC = 70 + r.nextInt(180);
  return Color.fromARGB(255, rC, gC, bC);
}

// ---------- Models ----------
class Piece {
  List<List<int>> shape;
  Color color;
  int x;
  int y;
  final String name;
  Piece(this.name, this.shape, this.color, {this.x = 3, this.y = -1});
  Piece.copy(Piece p)
      : shape = p.shape.map((r) => [...r]).toList(),
        color = p.color,
        x = p.x,
        y = p.y,
        name = p.name;
  void rotate() {
    final n = shape.length;
    final m = shape[0].length;
    List<List<int>> newShape = List.generate(m, (_) => List.filled(n, 0));
    for (int i = 0; i < n; i++)
      for (int j = 0; j < m; j++) newShape[j][n - 1 - i] = shape[i][j];
    shape = newShape;
  }

  List<Point<int>> cells() {
    List<Point<int>> out = [];
    for (int r = 0; r < shape.length; r++)
      for (int c = 0; c < shape[r].length; c++)
        if (shape[r][c] != 0) out.add(Point<int>(x + c, y + r));
    return out;
  }
}

// board
class Board {
  final List<List<Color?>> grid;
  Board() : grid = List.generate(rows, (_) => List.filled(cols, null));
  bool inside(int x, int y) => x >= 0 && x < cols && y < rows;
  bool collides(Piece p,
      {int dx = 0,
      int dy = 0,
      int level = 1,
      List<Point<int>> blockers = const []}) {
    for (final c in p.cells()) {
      final nx = c.x + dx;
      final ny = c.y + dy;
      if (nx < 0 || nx >= cols || ny < 0 || ny >= rows) return true;
      if (ny >= 0 && grid[ny][nx] != null) return true;
      if (level >= 3 && blockers.any((b) => b.x == nx && b.y == ny)) return true;
    }
    return false;
  }

  void lockPiece(Piece p) {
    for (final c in p.cells()) {
      if (c.y >= 0 && c.y < rows && c.x >= 0 && c.x < cols)
        grid[c.y][c.x] = p.color;
    }
  }

  List<Map<String, dynamic>> clearFullRowsWithInfo() {
    List<Map<String, dynamic>> cleared = [];
    for (int r = rows - 1; r >= 0; r--) {
      bool full = true;
      Set<Color> colors = {};
      for (int c = 0; c < cols; c++) {
        if (grid[r][c] == null) {
          full = false;
          break;
        } else
          colors.add(grid[r][c]!);
      }
      if (full) {
        cleared.add({
          'row': r,
          'uniform': colors.length == 1,
          'color': colors.length == 1 ? colors.first : null
        });
      }
    }
    if (cleared.isNotEmpty) {
      final toRemove =
          cleared.map<int>((m) => m['row'] as int).toList()..sort();
      for (final rr in toRemove.reversed) grid.removeAt(rr);
      while (grid.length < rows) grid.insert(0, List.filled(cols, null));
    }
    return cleared;
  }

  void reset() {
    for (int r = 0; r < rows; r++)
      for (int c = 0; c < cols; c++) grid[r][c] = null;
  }
}

// particle model
class Particle {
  Offset pos;
  Offset vel;
  final Color color;
  double life;
  Particle(this.pos, this.vel, this.color, this.life);
}

// ---------- SHAKE CONTROLLER ----------
class ShakeController {
  double power = 0.0;
  void trigger(double p) {
    power = max(power, p);
  }

  Offset tick(Random rnd) {
    if (power <= 0) return Offset.zero;
    final off =
        Offset((rnd.nextDouble() - 0.5) * power, (rnd.nextDouble() - 0.5) * power);
    power = power * 0.85;
    if (power < 0.02) power = 0.0;
    return off;
  }
}

// ---------- TetrisPage ----------
class TetrisPage extends StatefulWidget {
  const TetrisPage({super.key});
  @override
  State<TetrisPage> createState() => _TetrisPageState();
}

class _TetrisPageState extends State<TetrisPage>
    with SingleTickerProviderStateMixin {
  late Board board;
  late Piece current;
  late Piece nextPiece;
  late Timer timer;
  int tickMs = initialTickMs;
  int score = 0;
  int highScore = 0;
  List<GameScore> topScoresDetailed = [];
  int linesCleared = 0;
  int level = 1;
  bool paused = false;
  bool gameOver = false;
  final Random rnd = Random();
  SharedPreferences? prefs;
  final List<Particle> particles = [];

  // Tối ưu hiệu suất: Dùng AnimationController
  late AnimationController _animationController;
  
  // SỬ DỤNG 2 PLAYER: 1 cho BGM, 1 cho TẤT CẢ SFX
  final AudioPlayer bgmPlayer = AudioPlayer();
  final AudioPlayer sfxPlayer = AudioPlayer(); 
  

  bool soundAvailable = true;
  bool started = false;
  List<Point<int>> blockers = [];
  List<Map<String, dynamic>> scoreHistory = [];

  String playerName = 'Player';
  late TextEditingController playerNameController;

  // Biến hiệu ứng
  final ShakeController shake = ShakeController();
  double flashOpacity = 0.0;
  List<Offset> trailPositions = [];
  double wavePhase = 0.0;
  double hue = 0.0;

  @override
  void initState() {
    super.initState();
    playerNameController = TextEditingController(text: playerName);
    board = Board();
    _initPrefs();
    _spawnInitial();
    
    // Timer cho logic game
    timer = Timer.periodic(const Duration(milliseconds: 16), _tick);

    // Tối ưu hiệu suất: AnimationController cho UI effects
    _animationController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2000))
      ..addListener(_updateEffects)
      ..repeat();

    // Tối ưu âm thanh BGM
    bgmPlayer.setPlayerMode(PlayerMode.mediaPlayer);
    
    // Tối ưu âm thanh SFX (dùng cho tất cả SFX)
    // Chế độ lowLatency thường yêu cầu pre-load, nhưng sẽ phát nhanh hơn
    sfxPlayer.setPlayerMode(PlayerMode.lowLatency);
  }

  Future<void> _initPrefs() async {
    prefs = await SharedPreferences.getInstance();
    setState(() {
      highScore = prefs?.getInt('highscore') ?? 0;
      final savedScores = prefs?.getStringList('topScoresDetailed') ?? [];
      topScoresDetailed = savedScores.map((e) {
        try {
          return GameScore.fromJson(jsonDecode(e) as Map<String, dynamic>);
        } catch (_) {
          return GameScore(
              score: 0, playerName: 'Error', date: DateTime.now());
        }
      }).toList();
      topScoresDetailed.sort((b, a) => a.score.compareTo(b.score));
      if (topScoresDetailed.isNotEmpty) {
        highScore = max(highScore, topScoresDetailed.first.score);
      }
    });
  }

  Piece _randomPiece() {
    final keys = shapeTemplates.keys.toList();
    final name = keys[rnd.nextInt(keys.length)];
    final templ = shapeTemplates[name]!;
    final shape = templ.map((r) => [...r]).toList();
    return Piece(name, shape, randomColor(rnd));
  }

  void _spawnInitial() {
    current = _randomPiece()
      ..x = 3
      ..y = 0;
    nextPiece = _randomPiece();
  }

  void _showGameOverDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('GAME OVER! 💥'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Your Final Score: $score',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 18)),
              const SizedBox(height: 16),
              TextField(
                controller: playerNameController,
                decoration: const InputDecoration(
                  labelText: 'Enter your name',
                  border: OutlineInputBorder(),
                  hintText: 'Player Name',
                ),
                onChanged: (value) => playerName = value,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                playerName = playerNameController.text.trim().isEmpty
                    ? 'Player'
                    : playerNameController.text.trim();
                _saveScores();
                Navigator.of(context).pop();
                if (mounted) setState(() {});
              },
              child: const Text('OK', style: TextStyle(fontSize: 16)),
            ),
          ],
        );
      },
    );
  }

  void _spawnNext() async {
    current = nextPiece
      ..x = 3
      ..y = 0;
    nextPiece = _randomPiece();
    
    // Nếu khối mới va chạm ngay lập tức (Game Over)
    if (board.collides(current)) {
      gameOver = true;
      bgmPlayer.stop();
      _animationController.stop();

      // Dùng sfxPlayer để phát Game Over
      if (soundAvailable) {
        try {
          // Dùng await để đảm bảo âm thanh Game Over (dài) được ưu tiên
          await sfxPlayer.play(AssetSource('sounds/gameover.wav'));
        } catch (e) {
          if (kDebugMode) print('Game Over sound err: $e');
        }
      }
      
      // Tạm dừng một chút để âm thanh có thể bắt đầu (quan trọng cho Web/Mobile)
      await Future.delayed(const Duration(milliseconds: 100));

      // Hiển thị dialog sau khi âm thanh đã được kích hoạt
      if (mounted) {
        _showGameOverDialog();
      }
    }
  }

  // Hàm chạy 60fps, chỉ cập nhật biến hiệu ứng
  void _updateEffects() {
    _updateParticles();
    wavePhase += 0.04;
    hue = (hue + 0.3) % 360;
    if (flashOpacity > 0) {
      flashOpacity = max(0, flashOpacity - 0.015);
    }
    // Kích hoạt build lại (chỉ để rung)
    if (shake.power > 0 && mounted) {
      setState(() {});
    }
  }

  // Timer chạy logic game
  void _tick(Timer t) {
    if (paused || gameOver) return;
    
    _accumulate += 16;
    
    if (_accumulate >= tickMs) {
      _accumulate = 0;
      _dropTick();
    }
  }

  int _accumulate = 0;

  // Hàm logic chính, CẦN setState
  void _dropTick() {
    setState(() {
      if (!board.collides(current, dy: 1, level: level, blockers: blockers)) {
        current.y += 1;
        _emitTrailForPiece();
      } else {
        board.lockPiece(current);
        shake.trigger(3.5);
        
        // SFX: Lock
        _playSFX('sounds/lock.wav');
        
        final cleared = board.clearFullRowsWithInfo();
        if (cleared.isNotEmpty) {
          int num = cleared.length;
          int base = baseScore[num] ?? 0;
          int bonus = 0;
          for (final info in cleared) {
            if (info['uniform'] as bool) bonus += rowUniformBonus;
          }
          if (num == 4) {
            bool all = true;
            Color? c0;
            for (final info in cleared) {
              if (!(info['uniform'] as bool)) {
                all = false;
                break;
              }
              if (c0 == null)
                c0 = info['color'] as Color?;
              else if (c0 != info['color']) {
                all = false;
                break;
              }
            }
            if (all) bonus += fourRowsSameColorExtra;
            _triggerFlash();
            
            // SFX: Tetris
            _playSFX('sounds/tetris.wav');
          }
          score += base + bonus;
          linesCleared += num;

          level = (linesCleared ~/ linesPerLevel) + 1;
          tickMs = max(minTickMs, (initialTickMs * pow(0.75, level - 1)).toInt());
          _checkBlockers();

          for (final info in cleared)
            _emitParticlesForRow(
                info['row'] as int, (info['color'] as Color?) ?? Colors.white);
          
          // SFX: Clear
          _playSFX('sounds/clear.wav');
        }
        _spawnNext();
      }
    });
  }

  void _emitTrailForPiece() {
    for (final c in current.cells()) {
      if (c.y >= 0) {
        trailPositions.add(Offset(c.x + 0.0, c.y + 0.0));
      }
    }
    if (trailPositions.length > 60)
      trailPositions.removeRange(0, trailPositions.length - 60);
  }

  void _triggerFlash() {
    flashOpacity = 1.0;
  }

  void _emitParticlesForRow(int rowIndex, Color color) {
    final int count = 24;
    for (int i = 0; i < count; i++) {
      final dx = (i / (count - 1)) * cols;
      final px = dx + rnd.nextDouble() * 0.6;
      final py = rowIndex + rnd.nextDouble();
      final pos = Offset(px, py);
      final vel = Offset((rnd.nextDouble() - 0.5) * 3, -2 - rnd.nextDouble() * 2);
      particles.add(Particle(pos, vel, color, 400 + rnd.nextInt(400).toDouble()));
    }
  }

  // Hàm cập nhật hạt, không cần setState
  void _updateParticles() {
    final dt = 16.0;
    for (int i = particles.length - 1; i >= 0; i--) {
      final p = particles[i];
      p.life -= dt;
      if (p.life <= 0) {
        particles.removeAt(i);
        continue;
      }
      final dx = p.vel.dx;
      final dy = p.vel.dy + 0.08;
      p.vel = Offset(dx * 0.996, dy);
      p.pos = p.pos + p.vel * (dt / 16.0);
    }
    if (trailPositions.isNotEmpty) {
      if (trailPositions.isNotEmpty && rnd.nextInt(3) == 0)
        trailPositions.removeAt(0);
    }
  }
  
  // HÀM PHÁT SFX TỐI ƯU CHO PHÁT LIÊN TỤC TRÊN THIẾT BỊ DI ĐỘNG
  void _playSFX(String asset) {
    if (!soundAvailable) return;
    try {
      // Dùng lowLatency và KHÔNG DÙNG await
      // Chế độ lowLatency giúp hệ thống tối ưu phát liên tục
      sfxPlayer.play(AssetSource(asset.replaceFirst('sounds/', '')), 
                     mode: PlayerMode.lowLatency, 
                     volume: 1.0);
    } catch (e) {
      soundAvailable = false;
      if (kDebugMode) print('SFX sound err: $e');
    }
  }

  void _playBackgroundMusic() async {
    try {
      await bgmPlayer.setVolume(0.4);
      await bgmPlayer.setReleaseMode(ReleaseMode.loop);
      await bgmPlayer.play(AssetSource('sounds/game-minecraft-gaming-background-music-402451.mp3'));
    } catch (e) {
      if (kDebugMode) print('bgm err: $e');
    }
  }

  void _moveLeft() {
    setState(() {
      if (!board.collides(current, dx: -1)) current.x -= 1;
      // SFX: Move
      _playSFX('sounds/move.wav');
    });
  }

  void _moveRight() {
    setState(() {
      if (!board.collides(current, dx: 1)) current.x += 1;
      // SFX: Move
      _playSFX('sounds/move.wav');
    });
  }

  void _softDrop() {
    setState(() {
      if (!board.collides(current, dy: 1)) current.y += 1;
      _emitTrailForPiece();
      // SFX: Drop
      _playSFX('sounds/drop.wav');
    });
  }

  void _hardDrop() {
    setState(() {
      while (!board.collides(current, dy: 1, level: level, blockers: blockers)) {
        current.y += 1;
        _emitTrailForPiece();
      }
      board.lockPiece(current);
      shake.trigger(5.0);
      
      // SFX: Lock
      _playSFX('sounds/lock.wav');
      
      final cleared = board.clearFullRowsWithInfo();
      if (cleared.isNotEmpty) {
        int num = cleared.length;
        int base = baseScore[num] ?? 0;
        int bonus = 0;
        for (final info in cleared)
          if (info['uniform'] as bool) bonus += rowUniformBonus;
        if (num == 4) {
          bool all = true;
          Color? c0;
          for (final info in cleared) {
            if (!(info['uniform'] as bool)) {
              all = false;
              break;
            }
            if (c0 == null)
              c0 = info['color'] as Color?;
            else if (c0 != info['color']) {
              all = false;
              break;
            }
          }
          if (all) bonus += fourRowsSameColorExtra;
          _triggerFlash();
          // SFX: Tetris
          _playSFX('sounds/tetris.wav');
        }
        score += base + bonus;
        linesCleared += num;

        level = (linesCleared ~/ linesPerLevel) + 1;
        tickMs = max(minTickMs, (initialTickMs * pow(0.75, level - 1)).toInt());
        _checkBlockers();

        for (final info in cleared)
          _emitParticlesForRow(
              info['row'] as int, (info['color'] as Color?) ?? Colors.white);
        // SFX: Clear
        _playSFX('sounds/clear.wav');
      }
      _spawnNext();
    });
  }

  void _rotate() {
    setState(() {
      final saved = Piece.copy(current);
      current.rotate();
      if (board.collides(current)) {
        if (!board.collides(current, dx: -1))
          current.x -= 1;
        else if (!board.collides(current, dx: 1))
          current.x += 1;
        else
          current = saved;
      }
      // SFX: Rotate
      _playSFX('sounds/rotate.wav');
    });
  }

  void _togglePause() {
    setState(() {
      paused = !paused;
      if (paused) {
        _animationController.stop();
        bgmPlayer.pause();
      } else {
        _animationController.repeat();
        bgmPlayer.resume();
      }
    });
  }

  void _restart() {
    setState(() {
      board.reset();
      score = 0;
      linesCleared = 0;
      level = 1;
      tickMs = initialTickMs;
      _spawnInitial();
      paused = false;
      gameOver = false;
      particles.clear();
      trailPositions.clear();
      flashOpacity = 0;
    });
    _animationController.repeat();
    _playBackgroundMusic();
  }

  void _saveScores() {
    final newScore = GameScore(
      score: score,
      playerName: playerName.isEmpty ? 'Player' : playerName,
      date: DateTime.now(),
    );
    topScoresDetailed.add(newScore);
    topScoresDetailed.sort((b, a) => a.score.compareTo(b.score));
    if (topScoresDetailed.length > 10)
      topScoresDetailed = topScoresDetailed.sublist(0, 10);

    highScore = max(highScore, score);
    prefs?.setInt('highscore', highScore);

    final StringList =
        topScoresDetailed.map((e) => jsonEncode(e.toJson())).toList();
    prefs?.setStringList('topScoresDetailed', StringList);
  }

  void _checkBlockers() {
    if (level >= 3) {
      blockers.clear();
      final int count = min(level * 2, 12);
      for (int i = 0; i < count; i++) {
        int bx = rnd.nextInt(cols);
        int by = rnd.nextInt(rows ~/ 2) + rows ~/ 2;
        if (board.grid[by][bx] == null) {
          blockers.add(Point<int>(bx, by));
        }
      }
    } else {
      blockers.clear();
    }
  }

  @override
  void dispose() {
    timer.cancel();
    _animationController.removeListener(_updateEffects);
    _animationController.dispose();
    
    // Đảm bảo dừng và giải phóng cả hai trình phát
    bgmPlayer.dispose();
    sfxPlayer.dispose(); 

    playerNameController.dispose();
    super.dispose();
  }

  void _handleKey(RawKeyEvent event) {
    if (gameOver) return;
    if (event is RawKeyDownEvent && !event.repeat) {
      final k = event.logicalKey;
      if (k == LogicalKeyboardKey.arrowLeft)
        _moveLeft();
      else if (k == LogicalKeyboardKey.arrowRight)
        _moveRight();
      else if (k == LogicalKeyboardKey.arrowDown)
        _softDrop();
      else if (k == LogicalKeyboardKey.space)
        _hardDrop();
      else if (k == LogicalKeyboardKey.arrowUp)
        _rotate();
      else if (k == LogicalKeyboardKey.keyP)
        _togglePause();
      else if (k == LogicalKeyboardKey.keyR) _restart();
    }
  }

  // =========================================================================
  // ==================== BUILD METHOD ====================
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    if (!started) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: ElevatedButton.icon(
            icon: const Icon(Icons.play_arrow, size: 40),
            label: const Text('PLAY',
                style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 24),
              backgroundColor: Colors.blueAccent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: () {
              setState(() {
                started = true;
                paused = false;
                gameOver = false;
                score = 0;
                linesCleared = 0;
                level = 1;
                tickMs = initialTickMs;
                board.reset();
                particles.clear();
                trailPositions.clear();
                _spawnInitial();
              });
              _animationController.repeat();
              _playBackgroundMusic();
            },
          ),
        ),
      );
    }

    final Size size = MediaQuery.of(context).size;
    
    // Logic Adaptive Layout
    final Orientation orientation = MediaQuery.of(context).orientation;
    final bool useVerticalLayout = orientation == Orientation.portrait;

    final double maxSystemUIHeight = kToolbarHeight + 120;
    final double maxBoardHeight = size.height - maxSystemUIHeight;
    final double maxBoardWidth = size.width;
    
    double cellSize;
    // Bố cục ngang
    if (!useVerticalLayout) {
      final double boardAreaWidth = size.width * 0.62;
      final double boardAreaHeight = maxBoardHeight;
      final double cellSizeByHeight = (boardAreaHeight - 40) / rows;
      final double cellSizeByWidth = (boardAreaWidth - 40) / cols;
      cellSize = min(cellSizeByHeight, cellSizeByWidth).clamp(14.0, 36.0);
    } 
    // Bố cục dọc (Tối ưu hóa)
    else {
      // Tính toán để Board vừa vặn với chiều rộng màn hình (chiều rộng ưu tiên)
      double cellW = (maxBoardWidth - 24) / cols; 
      // Giới hạn Board không chiếm quá 60% chiều cao màn hình để nhường chỗ cho Info
      double cellHMax = (maxBoardHeight * 0.60) / rows; 
      
      cellSize = min(cellW, cellHMax).clamp(14.0, 36.0); 
    }


    // Kích thước Board cuối cùng
    final boardDisplayWidth = cols * cellSize;
    final boardDisplayHeight = rows * cellSize;

    final Offset shakeOffset = shake.tick(rnd); 

    // Kích thước ô "Next"
    final double nextPieceBoxSize = useVerticalLayout ? (cellSize * 3.5) : (cellSize * 4.0);
    final double nextPieceFontSize = useVerticalLayout ? 12.0 : 14.0;
    final EdgeInsets nextPiecePadding = useVerticalLayout ? const EdgeInsets.all(4) : const EdgeInsets.all(8);

    Widget nextPieceWidget = Container(
      margin: const EdgeInsets.all(8),
      padding: nextPiecePadding, 
      decoration: BoxDecoration(border: Border.all(color: Colors.grey), color: Colors.black54),
      child: Column(
        children: [
          Text('Next', style: TextStyle(fontSize: nextPieceFontSize)), 
          const SizedBox(height: 4),
          if (level < 3)
            CustomPaint(
              size: Size(nextPieceBoxSize, nextPieceBoxSize), 
              painter: NextPiecePainter(nextPiece, cellSize, cellPadding),
            )
          else
            Container(
              width: nextPieceBoxSize, 
              height: nextPieceBoxSize, 
              alignment: Alignment.center,
              child: const Text(
                "???",
                style: TextStyle(color: Colors.redAccent, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
        ],
      ),
    );


    // TINH CHỈNH UI: Biến linh hoạt cho font/padding
    final double topScoreTitleSize = useVerticalLayout ? 13.0 : 14.0;
    final double topScoreNameSize = useVerticalLayout ? 11.0 : 12.0;
    final double topScoreScoreSize = useVerticalLayout ? 10.0 : 11.0;
    final EdgeInsets topScoreContainerPadding = useVerticalLayout ? const EdgeInsets.all(6) : const EdgeInsets.all(8);
    final EdgeInsets topScoreRowPadding = useVerticalLayout ? const EdgeInsets.symmetric(vertical: 0.5) : const EdgeInsets.symmetric(vertical: 1.0);

    // *** WIDGET TOP SCORES CHỈ HIỂN THỊ KHI GAME OVER HOẶC LUÔN HIỂN THỊ TRONG BỐ CỤC NGANG ***
    Widget topScoresWidget = Container(
      padding: topScoreContainerPadding, 
      margin: useVerticalLayout ? const EdgeInsets.symmetric(horizontal: 12.0) : const EdgeInsets.all(0),
      decoration: BoxDecoration(border: Border.all(color: Colors.grey), color: Colors.black54),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Top Scores:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: topScoreTitleSize)), 
          const SizedBox(height: 4),
          for (int i=0;i<min(5, topScoresDetailed.length);i++) 
            Padding(
              padding: topScoreRowPadding, 
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('${i+1}. ${topScoresDetailed[i].playerName}', style: TextStyle(fontWeight: FontWeight.w500, fontSize: topScoreNameSize)), 
                  Text(
                    '${topScoresDetailed[i].score} (${topScoresDetailed[i].date.day}/${topScoresDetailed[i].date.month})',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.cyanAccent, fontSize: topScoreScoreSize), 
                  ),
                ],
              ),
            ),
        ],
      ),
    );


    Widget infoPanel = SizedBox(
      width: useVerticalLayout ? null : max(240.0, min(320.0, size.width*0.34)),
      child: Column(
        mainAxisAlignment: useVerticalLayout ? MainAxisAlignment.center : MainAxisAlignment.start,
        crossAxisAlignment: useVerticalLayout ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
        children: [
          
          // Bố cục DỌC (điện thoại) - Tối ưu hóa hiển thị
          if (useVerticalLayout)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12.0),
              child: Column( // Column chính để xếp các khối info theo chiều dọc
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row( // Row để xếp ngang Info và Next
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Gộp Score, Lines, Level, High Score vào một hàng duy nhất
                      Expanded(
                        child: Wrap(
                          spacing: 12.0, // Khoảng cách giữa các mục
                          runSpacing: 4.0,
                          children: [
                            _infoLabel('Score: $score', useVerticalLayout),
                            _infoLabel('Lines: $linesCleared', useVerticalLayout),
                            _infoLabel('Level: $level', useVerticalLayout),
                            _infoLabel('High Score: $highScore', useVerticalLayout),
                          ],
                        ),
                      ),
                      // Ô Next Piece
                      nextPieceWidget,
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Hiển thị PAUSED/GAME OVER
                  if (paused) const Center(child: Text('PAUSED', style: TextStyle(color: Colors.yellow, fontSize: 18, fontWeight: FontWeight.bold))),
                  if (gameOver) const Center(child: Text('GAME OVER', style: TextStyle(color: Colors.redAccent, fontSize: 18, fontWeight: FontWeight.bold))),
                  
                  // Chỉ hiển thị Top Scores khi Game Over
                  if (gameOver) ...[
                    const SizedBox(height: 16),
                    topScoresWidget,
                  ],
                ],
              ),
            )
          // Bố cục NGANG (máy tính)
          else 
            ...[
              const SizedBox(height: 8),
              nextPieceWidget, 
              const SizedBox(height: 8),
              _infoRow('Score', '$score', useVerticalLayout), 
              _infoRow('Lines', '$linesCleared', useVerticalLayout),
              _infoRow('Level', '$level', useVerticalLayout),
              _infoRow('High Score', '$highScore', useVerticalLayout),
              const SizedBox(height: 8),
              // *** LUÔN HIỂN THỊ TOP SCORES TRONG BỐ CỤC NGANG ***
              topScoresWidget,
            ],
          
          // Hiển thị Paused/Game Over trong bố cục ngang (nếu là dọc thì đã hiển thị ở trên)
          if (!useVerticalLayout)
            Column( 
              children: [
                const SizedBox(height: 20),
                if (paused) const Text('PAUSED', style: TextStyle(color: Colors.yellow, fontSize: 28, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
                if (gameOver) const Text('GAME OVER', style: TextStyle(color: Colors.redAccent, fontSize: 28, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
              ],
            )
        ],
      ),
    );


    Widget tetrisBoard = Transform.translate(
      offset: shakeOffset, 
      child: Container(
        width: boardDisplayWidth + 12, 
        height: boardDisplayHeight + 12,
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: Colors.black87,
          border: Border.all(color: Colors.grey.shade800, width: 2),
        ),
        child: Stack(
          children: [
            CustomPaint(
              size: Size(boardDisplayWidth, boardDisplayHeight),
              painter: BoardPainterWithEffects(
                board,
                current,
                cellSize,
                cellPadding,
                particles,
                level,
                blockers,
                trailPositions,
                wavePhase,
                hue,
                flashOpacity,
                repaint: _animationController, // Tối ưu hiệu suất
              ),
            ),
          ],
        ),
      ),
    );


    // Bố cục chính
    Widget mainContent;
    if (useVerticalLayout) {
      // Bố cục cho điện thoại/tablet DỌC (Board trên, Info dưới)
      mainContent = Column(
        children: [
          Center(child: tetrisBoard), // Board ở trên, căn giữa
          Expanded(child: SingleChildScrollView(child: infoPanel)), // Info Panel ở dưới, cho phép cuộn
        ],
      );
    } else {
      // Bố cục cho tablet/desktop NGANG (Board trái, Info phải)
      mainContent = Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            tetrisBoard,
            infoPanel,
          ],
        ),
      );
    }


    return RawKeyboardListener(
      focusNode: FocusNode()..requestFocus(),
      autofocus: true,
      onKey: _handleKey,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Tetris Flutter - Full FX', style: TextStyle(fontSize: 18)),
          centerTitle: true,
          actions: [
            IconButton(icon: Icon(paused ? Icons.play_arrow : Icons.pause), onPressed: _togglePause),
            IconButton(icon: const Icon(Icons.replay), onPressed: _restart),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: mainContent,
            ),
            Container(
              color: Colors.black54,
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _ctrlBtn(Icons.arrow_left, _moveLeft),
                  _ctrlBtn(Icons.arrow_drop_down, _softDrop),
                  _ctrlBtn(Icons.arrow_right, _moveRight),
                  _ctrlBtn(Icons.rotate_right, _rotate),
                  _ctrlBtn(Icons.keyboard_double_arrow_down, _hardDrop),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ctrlBtn(IconData ic, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Colors.grey[800], shape: BoxShape.circle),
        child: Icon(ic, size: 32),
      ),
    );
  }

  // Widget hiển thị thông tin dạng label (cho chế độ dọc)
  Widget _infoLabel(String text, bool isVertical) {
    const double fontSize = 13.0;
    return Text(
      text,
      style: const TextStyle(fontSize: fontSize, fontWeight: FontWeight.bold),
    );
  }

  // Widget hiển thị thông tin dạng Row (cho chế độ ngang)
  Widget _infoRow(String name, String val, bool isVertical) {
    // Font và padding nhỏ hơn nếu là chiều dọc (nhưng chế độ dọc không dùng hàm này)
    final double fontSize = isVertical ? 12.0 : 13.0;
    final double verticalPadding = isVertical ? 1.0 : 2.0;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: verticalPadding, horizontal: 4), 
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(name, style: TextStyle(fontSize: fontSize)),
          SizedBox(width: 10),
          Text(val, style: TextStyle(fontWeight: FontWeight.bold, fontSize: fontSize)),
        ],
      ),
    );
  }
}

// ---------- BoardPainterWithEffects ----------
class BoardPainterWithEffects extends CustomPainter {
  final Board board;
  final Piece current;
  final double cellSize;
  final double padding;
  final List<Particle> particles;
  final int level;
  final List<Point<int>> blockers;
  final List<Offset> trailPositions;
  final double wavePhase;
  final double hue;
  final double flashOpacity;

  // Tối ưu hiệu suất: Thêm {Listenable? repaint}
  BoardPainterWithEffects(
    this.board,
    this.current,
    this.cellSize,
    this.padding,
    this.particles,
    this.level,
    this.blockers,
    this.trailPositions,
    this.wavePhase,
    this.hue,
    this.flashOpacity,
    {Listenable? repaint} // Thêm tham số này
  ) : super(repaint: repaint); // Và truyền nó vào super()

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint();

    // 1) dynamic gradient background
    final Color bg1 = HSVColor.fromAHSV(1.0, hue % 360, 0.6, 0.18).toColor();
    final Color bg2 = HSVColor.fromAHSV(1.0, (hue + 50) % 360, 0.8, 0.22).toColor();
    final Rect boardRect = Offset.zero & size;
    p.shader = LinearGradient(colors: [bg1, bg2], begin: Alignment.topLeft, end: Alignment.bottomRight).createShader(boardRect);
    canvas.drawRect(boardRect, p);
    p.shader = null;

    // 2) energy wave
    final wavePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(1.0, cellSize * 0.06)
      ..color = Colors.white.withOpacity(0.06);
    final Path path = Path();
    final double w = size.width;
    final double h = size.height;
    final double amp = 6 + (level.clamp(1, 8) * 0.8);
    for (double x = 0; x <= w; x += 6) {
      final double nx = x / w;
      final double y = h*0.5 + sin((nx * 6.0) + wavePhase) * amp * (0.5 + 0.5 * sin(wavePhase*0.3));
      if (x==0) path.moveTo(x, y);
      else path.lineTo(x, y);
    }
    canvas.drawPath(path, wavePaint);

    // 3) draw grid cells (board)
    for (int r=0;r<rows;r++){
      for (int c=0;c<cols;c++){
        final color = board.grid[r][c];
        if (color!=null){
          final rect = Rect.fromLTWH(c*cellSize+padding, r*cellSize+padding, cellSize-2*padding, cellSize-2*padding);
          p.color = color;
          canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.12)), p);
        } else {
          final rect = Rect.fromLTWH(c*cellSize+padding, r*cellSize+padding, cellSize-2*padding, cellSize-2*padding);
          p.color = Colors.white.withOpacity(0.02);
          canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.08)), p);
        }
      }
    }

    // 4) trail glow (ĐÃ TỐI ƯU HÓA - LOẠI BỎ MaskFilter.blur)
    for (int i = 0; i < trailPositions.length; i++) {
      // Độ mờ giảm dần
      final alpha = (1.0 - (i / trailPositions.length)) * 0.20; 
      final pos = trailPositions[i];
      // Vẽ một hình chữ nhật nhỏ hơn, mờ hơn (không dùng blur tốn kém)
      final glowRect = Rect.fromLTWH(pos.dx*cellSize + cellSize*0.15, pos.dy*cellSize + cellSize*0.15, cellSize*0.7, cellSize*0.7);
      
      p.color = current.color.withOpacity(alpha);
      canvas.drawRRect(RRect.fromRectAndRadius(glowRect, Radius.circular(cellSize*0.12)), p);
    }
    
    // 5) draw current piece
    for (final cc in current.cells()) {
      if (cc.y>=0){
        final rect = Rect.fromLTWH(cc.x*cellSize+padding, cc.y*cellSize+padding, cellSize-2*padding, cellSize-2*padding);
        
        // Vẽ hiệu ứng đổ bóng mờ nhẹ nhàng hơn 
        p.color = current.color.withOpacity(0.15); 
        p.maskFilter = MaskFilter.blur(BlurStyle.normal, cellSize*0.25);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.12)), p);
        p.maskFilter = null;
        
        // Vẽ khối chính
        p.color = current.color;
        canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.12)), p);
      }
    }

    // 6) blockers
    p.color = Colors.grey.shade700.withOpacity(0.9);
    for (final b in blockers) {
      final rect = Rect.fromLTWH(b.x*cellSize+padding, b.y*cellSize+padding, cellSize-2*padding, cellSize-2*padding);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.12)), p);
    }

    // 7) particles
    for (final part in particles){
      final px = part.pos.dx * cellSize;
      final py = part.pos.dy * cellSize;
      final r = max(1.0, cellSize*0.12);
      p.color = part.color.withOpacity(max(0, part.life/600.0));
      canvas.drawCircle(Offset(px, py), r, p);
    }

    // 8) flash overlay
    if (flashOpacity > 0) {
      final Paint fp = Paint()..color = Colors.white.withOpacity(flashOpacity.clamp(0.0, 1.0));
      canvas.drawRect(boardRect, fp);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

// ---------- NextPiecePainter ----------
class NextPiecePainter extends CustomPainter {
  final Piece piece;
  final double cellSize;
  final double padding;
  NextPiecePainter(this.piece, this.cellSize, this.padding);
  @override
  void paint(Canvas canvas, Size size) {
    Paint p = Paint()..color = piece.color;
    for (int r=0;r<piece.shape.length;r++){
      for (int c=0;c<piece.shape[r].length;c++){
        if (piece.shape[r][c]!=0){
          final rect = Rect.fromLTWH(c*cellSize+padding, r*cellSize+padding, cellSize-2*padding, cellSize-2*padding);
          canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(cellSize*0.12)), p);
        }
      }
    }
  }
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate)=>true;
}