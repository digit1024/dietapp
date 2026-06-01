import 'package:flutter/material.dart';

class MacroChips extends StatelessWidget {
  const MacroChips({
    super.key,
    required this.protein,
    required this.carbs,
    required this.fat,
  });

  final double protein;
  final double carbs;
  final double fat;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _chip(context, 'P', protein.round(), Colors.blue),
        _chip(context, 'C', carbs.round(), Colors.orange),
        _chip(context, 'F', fat.round(), Colors.purple),
      ],
    );
  }

  Widget _chip(BuildContext context, String label, int value, Color color) {
    return Chip(
      avatar: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.2),
        child: Text(label, style: TextStyle(color: color, fontSize: 12)),
      ),
      label: Text('${value}g'),
    );
  }
}
