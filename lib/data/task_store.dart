
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/assignment.dart';

/// Tasks saved per locally registered account on this device/browser.
class TaskStore extends ChangeNotifier {
  TaskStore();

  final SharedPreferencesAsync _preferences = SharedPreferencesAsync();
  final List<Assignment> _tasks = <Assignment>[];

  Future<void> _writeQueue = Future<void>.value();

  String? _activeKey;
  bool _disposed = false;

  List<Assignment> get tasks =>
      List<Assignment>.unmodifiable(_tasks);

  List<Assignment> get pending {
    final result = _tasks
        .where((task) => !task.isCompleted)
        .toList();

    result.sort(
      (a, b) => a.dueDate.compareTo(b.dueDate),
    );

    return result;
  }

  /// Loads assignments belonging to the signed-in account.
  Future<void> loadForAccount(String email) async {
    await _writeQueue;

    final normalized = email.trim().toLowerCase();

    final key =
        'assignment_manager_user_tasks_v1_'
        '${base64UrlEncode(utf8.encode(normalized))}';

    _activeKey = key;
    _tasks.clear();

    try {
      final raw = await _preferences.getString(key);

      if (raw != null) {
        final decoded = jsonDecode(raw);

        if (decoded is! List) {
          throw const FormatException(
            'Invalid saved assignment data.',
          );
        }

        _tasks.addAll(
          decoded.map(
            (item) => _fromJson(
              Map<String, dynamic>.from(item as Map),
            ),
          ),
        );
      }
    } catch (error) {
      _activeKey = null;
      _tasks.clear();

      if (!_disposed) {
        notifyListeners();
      }

      throw StateError(
        'Could not load saved tasks: $error',
      );
    }

    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Clears tasks when the user signs out.
  void signOut() {
    _activeKey = null;
    _tasks.clear();

    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Converts an assignment into JSON.
  Map<String, dynamic> _toJson(Assignment task) =>
      <String, dynamic>{
        'id': task.id,
        'title': task.title,
        'subject': task.subject,
        'source': task.source,
        'dueDate': task.dueDate.toIso8601String(),
        'priority': task.priority.name,
        'notes': task.notes,
        'isCompleted': task.isCompleted,
        'subtasks': task.subtasks,
        'checkedSubtasks': task.checkedSubtasks,
      };

  /// Converts saved JSON back into an assignment.
  Assignment _fromJson(Map<String, dynamic> json) {
    final rawSubtasks = json['subtasks'];

    final subtasks = rawSubtasks is List
        ? rawSubtasks
            .map((value) => value.toString())
            .toList()
        : <String>[
            'Start assignment',
            'Review work',
            'Submit assignment',
          ];

    final task = Assignment(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      subject: json['subject']?.toString() ?? '',
      source: json['source']?.toString() ?? '',
      dueDate: DateTime.tryParse(
            json['dueDate']?.toString() ?? '',
          ) ??
          DateTime.now(),
      priority: TaskPriority.values.firstWhere(
        (priority) =>
            priority.name == json['priority'],
        orElse: () => TaskPriority.medium,
      ),
      notes: json['notes']?.toString() ?? '',
      isCompleted: json['isCompleted'] == true,
      subtasks: subtasks,
    );

    final flags = json['checkedSubtasks'];

    if (flags is List) {
      for (
        var i = 0;
        i < flags.length &&
            i < task.checkedSubtasks.length;
        i++
      ) {
        task.checkedSubtasks[i] = flags[i] == true;
      }
    }

    return task;
  }

  /// Saves changes and reports whether saving succeeded.
  Future<bool> _persistChanges() {
    final key = _activeKey;

    if (key == null) {
      throw StateError(
        'Please log in before editing assignments.',
      );
    }

    final snapshot = jsonEncode(
      _tasks.map(_toJson).toList(),
    );

    if (!_disposed) {
      notifyListeners();
    }

    final saveResult = _writeQueue.then((_) async {
      try {
        await _preferences.setString(key, snapshot);
        return true;
      } catch (error) {
        debugPrint(
          'Unable to save assignments: $error',
        );
        return false;
      }
    });

    _writeQueue = saveResult.then<void>((_) {});

    return saveResult;
  }

  Future<void> waitForPendingSaves() =>
      _writeQueue;

  /// Adds an assignment and reports save success.
  ///
  /// If saving fails, the new assignment is removed.
  Future<bool> addAssignment(
    Assignment task,
  ) async {
    _tasks.add(task);

    try {
      final saved = await _persistChanges();

      if (!saved) {
        _tasks.remove(task);

        if (!_disposed) {
          notifyListeners();
        }
      }

      return saved;
    } catch (error) {
      _tasks.remove(task);

      if (!_disposed) {
        notifyListeners();
      }

      debugPrint(
        'Failed to add assignment: $error',
      );

      return false;
    }
  }

  /// Updates assignment details, deadline, and priority.
  ///
  /// Original values are restored if saving fails.
  Future<bool> updateAssignment(
    Assignment task, {
    required String title,
    required String notes,
    DateTime? dueDate,
    TaskPriority? priority,
  }) async {
    final index = _tasks.indexWhere(
      (item) => item.id == task.id,
    );

    if (index == -1 || title.trim().isEmpty) {
      return false;
    }

    final currentTask = _tasks[index];

    // Back up the original values.
    final oldTitle = currentTask.title;
    final oldNotes = currentTask.notes;
    final oldDueDate = currentTask.dueDate;
    final oldPriority = currentTask.priority;

    // Apply the edited values.
    currentTask.title = title.trim();
    currentTask.notes = notes.trim();

    if (dueDate != null) {
      currentTask.dueDate = dueDate;
    }

    if (priority != null) {
      currentTask.priority = priority;
    }

    try {
      final saved = await _persistChanges();

      if (saved) {
        return true;
      }
    } catch (error) {
      debugPrint(
        'Failed to update assignment: $error',
      );
    }

    // Restore original values after a failed save.
    currentTask.title = oldTitle;
    currentTask.notes = oldNotes;
    currentTask.dueDate = oldDueDate;
    currentTask.priority = oldPriority;

    if (!_disposed) {
      notifyListeners();
    }

    return false;
  }

  /// Deletes an assignment.
  void deleteAssignment(Assignment task) {
    final index = _tasks.indexWhere(
      (item) => item.id == task.id,
    );

    if (index == -1) {
      return;
    }

    _tasks.removeAt(index);
    _persistChanges();
  }

  /// Updates a subtask's completion status.
  void toggleSubtask(
    Assignment task,
    int index,
    bool value,
  ) {
    if (index < 0 ||
        index >= task.checkedSubtasks.length) {
      return;
    }

    task.checkedSubtasks[index] = value;
    _persistChanges();
  }

  /// Marks an assignment as completed.
  void complete(Assignment task) {
    if (task.isCompleted) {
      return;
    }

    task.isCompleted = true;
    _persistChanges();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
