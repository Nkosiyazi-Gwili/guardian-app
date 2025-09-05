import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shake/shake.dart';
import 'package:haptic_feedback/haptic_feedback.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  runApp(const TheGuardianApp());
}

class TheGuardianApp extends StatelessWidget {
  const TheGuardianApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'The Guardian App - SA',
      theme: ThemeData(
        primarySwatch: Colors.blue,
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String phoneNumber = '';
  String statusMessage = 'Select emergency contact';
  bool isLoading = false;
  Position? currentPosition;
  String currentAddress = '';
  String selectedMessage = '';
  
  // Shake detection variables
  late ShakeDetector detector;
  double _shakeThreshold = 2.7;
  bool _isShakeDetectionActive = false;
  DateTime _lastShakeTime = DateTime.now();
  
  // New settings
  bool _autoCallEnabled = true;
  int _callDelaySeconds = 5;
  bool _cloudLoggingEnabled = false;
  
  List<EmergencyContact> emergencyContacts = [];
  EmergencyContact? selectedContact;
  
  final Color primaryBlue = const Color(0xFF0A1931);
  final Color accentGold = const Color(0xFFD4AF37);
  final Color lightBlue = const Color(0xFFDAE6F2);
  
  static const platform = MethodChannel('the_guardian_app/sms');
  final FirebaseAnalytics analytics = FirebaseAnalytics.instance;
  final CollectionReference panicEvents = FirebaseFirestore.instance.collection('panic_events');
  
  final List<String> emergencyMessages = [
    'I need your help immediately!',
    'Emergency! Please come quickly!',
    'I am in danger and need assistance!',
    'Car accident! Need help at this location!',
    'Medical emergency! Send help urgently!',
    'I feel unsafe and need someone to check on me!',
  ];

  @override
  void initState() {
    super.initState();
    selectedMessage = emergencyMessages[0];
    _requestPermissions();
    _loadSavedContacts();
    _loadSettings();
    
    // Initialize shake detector
    detector = ShakeDetector.autoStart(
      onPhoneShake: (ShakeEvent event) {
        _onShakeDetected();
      },
      shakeSlopTimeMS: 500,
      shakeCountResetTime: 3000,
      shakeThresholdGravity: _shakeThreshold,
    );
    
    if (!_isShakeDetectionActive) {
      detector.stopListening();
    }
  }

  @override
  void dispose() {
    detector.stopListening();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _shakeThreshold = prefs.getDouble('shake_threshold') ?? 2.7;
      _isShakeDetectionActive = prefs.getBool('shake_enabled') ?? false;
      _autoCallEnabled = prefs.getBool('auto_call_enabled') ?? true;
      _callDelaySeconds = prefs.getInt('call_delay_seconds') ?? 5;
      _cloudLoggingEnabled = prefs.getBool('cloud_logging_enabled') ?? false;
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('shake_threshold', _shakeThreshold);
    await prefs.setBool('shake_enabled', _isShakeDetectionActive);
    await prefs.setBool('auto_call_enabled', _autoCallEnabled);
    await prefs.setInt('call_delay_seconds', _callDelaySeconds);
    await prefs.setBool('cloud_logging_enabled', _cloudLoggingEnabled);
    
    // Recreate detector with new settings
    detector.stopListening();
    detector = ShakeDetector.autoStart(
      onPhoneShake: (ShakeEvent event) {
        _onShakeDetected();
      },
      shakeSlopTimeMS: 500,
      shakeCountResetTime: 3000,
      shakeThresholdGravity: _shakeThreshold,
    );
    
    if (!_isShakeDetectionActive) {
      detector.stopListening();
    }
  }

  Future<void> _logPanicEventToCloud(String message, int contactsNotified, bool success) async {
    if (!_cloudLoggingEnabled) return;
    
    try {
      await panicEvents.add({
        'timestamp': FieldValue.serverTimestamp(),
        'message': message,
        'location': currentAddress,
        'coordinates': currentPosition != null 
            ? '${currentPosition!.latitude},${currentPosition!.longitude}'
            : 'Unknown',
        'contacts_notified': contactsNotified,
        'success': success,
        'device_info': 'Android',
        'auto_called': _autoCallEnabled,
      });
      
      await analytics.logEvent(
        name: 'panic_alert_sent',
        parameters: {
          'contacts_notified': contactsNotified,
          'success': success,
          'auto_call': _autoCallEnabled,
        },
      );
    } catch (e) {
      print('Failed to log to cloud: $e');
    }
  }

  void _onShakeDetected() {
    DateTime now = DateTime.now();
    if (now.difference(_lastShakeTime).inMilliseconds > 1000) {
      _lastShakeTime = now;
      
      Haptics.vibrate(HapticsType.medium);
      _showShakeConfirmationDialog();
    }
  }

  void _showShakeConfirmationDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Emergency Alert'),
          content: const Text('Shake detected! Send emergency alert?'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
              },
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                _sendEmergencyAlert();
              },
              child: const Text('Send Alert'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _loadSavedContacts() async {
    final prefs = await SharedPreferences.getInstance();
    final contactsJson = prefs.getStringList('emergency_contacts');
    
    if (contactsJson != null) {
      setState(() {
        emergencyContacts = contactsJson
            .map((json) => EmergencyContact.fromJson(jsonDecode(json)))
            .toList();
      });
    }
  }

  Future<void> _saveContacts() async {
    final prefs = await SharedPreferences.getInstance();
    final contactsJson = emergencyContacts
        .map((contact) => jsonEncode(contact.toJson()))
        .toList();
    await prefs.setStringList('emergency_contacts', contactsJson);
  }

  Future<void> _requestPermissions() async {
    await [
      Permission.sms, 
      Permission.location,
      Permission.activityRecognition,
    ].request();
  }

  Future<void> _getCurrentLocation() async {
    setState(() {
      isLoading = true;
      statusMessage = 'Getting your location...';
    });

    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        setState(() {
          statusMessage = 'Location services are disabled';
          isLoading = false;
        });
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          setState(() {
            statusMessage = 'Location permissions are denied';
            isLoading = false;
          });
          return;
        }
      }

      Position position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );

      List<Placemark> placemarks = await placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      );

      Placemark placemark = placemarks[0];
      String address = '${placemark.street}, ${placemark.locality}, ${placemark.administrativeArea}';

      setState(() {
        currentPosition = position;
        currentAddress = address;
        statusMessage = 'Location acquired successfully';
        isLoading = false;
      });

    } catch (e) {
      setState(() {
        statusMessage = 'Error getting location: ${e.toString()}';
        isLoading = false;
      });
    }
  }

  void _addManualContact() {
    if (phoneNumber.isEmpty) {
      setState(() => statusMessage = 'Please enter a phone number first');
      return;
    }

    EmergencyContact newContact = EmergencyContact(
      name: 'Manual Contact',
      phoneNumber: phoneNumber,
    );
    
    setState(() {
      emergencyContacts.add(newContact);
      selectedContact = newContact;
      statusMessage = 'Manual contact added';
    });
    
    _saveContacts();
  }

  String _formatSANumber(String rawNumber) {
    String cleanNumber = rawNumber.replaceAll(RegExp(r'[^0-9+]'), '');
    
    if (cleanNumber.startsWith('0')) {
      return '+27${cleanNumber.substring(1)}';
    }
    
    if (cleanNumber.startsWith('27') && !cleanNumber.startsWith('+27')) {
      return '+$cleanNumber';
    }
    
    if (!cleanNumber.startsWith('+')) {
      return '+27$cleanNumber';
    }
    
    return cleanNumber;
  }

  Future<bool> _checkSmsPermission() async {
    try {
      final bool hasPermission = await platform.invokeMethod('checkSmsPermission');
      return hasPermission;
    } catch (e) {
      return false;
    }
  }

  Future<void> _sendSMSDirectly(String phoneNumber, String message) async {
    try {
      // Check if we have SMS permission
      final bool hasPermission = await _checkSmsPermission();
      if (!hasPermission) {
        // Request SMS permission
        if (!await Permission.sms.isGranted) {
          await Permission.sms.request();
          if (!await Permission.sms.isGranted) {
            throw 'SMS permission denied';
          }
        }
      }

      // Use platform channel to send SMS
      final Map<String, dynamic> params = {
        'phoneNumber': phoneNumber,
        'message': message,
      };

      await platform.invokeMethod('sendSMS', params);
      
    } catch (e) {
      throw 'Failed to send SMS: ${e.toString()}';
    }
  }

  Future<int> _sendMultipleSMS(List<String> numbers, String message) async {
    int successfulSends = 0;
    
    for (String number in numbers) {
      try {
        await _sendSMSDirectly(number, message);
        successfulSends++;
        await Future.delayed(const Duration(milliseconds: 1000)); // Delay between sends
      } catch (e) {
        print('Failed to send to $number: $e');
      }
    }
    
    return successfulSends;
  }

  Future<void> _makeEmergencyCall(String number) async {
    final Uri telUri = Uri(scheme: 'tel', path: number);
    
    if (await canLaunchUrl(telUri)) {
      try {
        await launchUrl(telUri);
        print('Emergency call initiated to $number');
      } catch (e) {
        print('Failed to make call: $e');
      }
    } else {
      print('Could not launch phone call interface');
    }
  }

  Future<void> _performAutoCall(List<String> numbersToAlert) async {
    if (!_autoCallEnabled || numbersToAlert.isEmpty) return;
    
    // Delay the call based on user setting
    await Future.delayed(Duration(seconds: _callDelaySeconds));
    
    // Call the first emergency contact
    await _makeEmergencyCall(numbersToAlert.first);
  }

  Future<void> _sendEmergencyAlert() async {
    if (emergencyContacts.isEmpty && phoneNumber.isEmpty) {
      setState(() => statusMessage = 'Please add at least one emergency contact');
      return;
    }

    List<String> numbersToAlert = [];
    
    if (emergencyContacts.isNotEmpty) {
      numbersToAlert.addAll(emergencyContacts.map((contact) => contact.phoneNumber));
    } else if (phoneNumber.isNotEmpty) {
      numbersToAlert.add(_formatSANumber(phoneNumber));
    }

    setState(() {
      isLoading = true;
      statusMessage = 'Sending emergency alert...';
    });

    try {
      if (currentPosition == null) {
        await _getCurrentLocation();
        if (currentPosition == null) {
          setState(() {
            isLoading = false;
            statusMessage = 'Could not get location';
          });
          return;
        }
      }

      String message = '''
$selectedMessage

📍 LOCATION:
${currentAddress.isNotEmpty ? currentAddress : 'Location not available'}

🌐 COORDINATES:
Latitude: ${currentPosition!.latitude.toStringAsFixed(6)}
Longitude: ${currentPosition!.longitude.toStringAsFixed(6)}

🕐 TIMESTAMP: ${DateTime.now()}

Sent via The Guardian App - Stay Safe
''';

      int successfulSends = await _sendMultipleSMS(numbersToAlert, message);
      
      setState(() {
        statusMessage = 'Emergency alert sent to $successfulSends/${numbersToAlert.length} contact(s)';
      });
      
      // Log to cloud
      await _logPanicEventToCloud(
        'Emergency alert sent', 
        successfulSends, 
        successfulSends > 0
      );
      
      // Initiate auto call if enabled
      if (successfulSends > 0 && _autoCallEnabled) {
        _performAutoCall(numbersToAlert);
      }
      
    } catch (e) {
      setState(() {
        statusMessage = 'Failed to send alert: ${e.toString()}';
      });
      
      // Log failure to cloud
      await _logPanicEventToCloud(
        'Failed to send alert: ${e.toString()}', 
        0, 
        false
      );
    } finally {
      setState(() {
        isLoading = false;
      });
    }
  }

  void _removeContact(EmergencyContact contact) {
    setState(() {
      emergencyContacts.remove(contact);
      if (selectedContact == contact) {
        selectedContact = emergencyContacts.isNotEmpty ? emergencyContacts.first : null;
      }
      _saveContacts();
    });
  }

  void _showContactManagementDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Manage Emergency Contacts'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: emergencyContacts.length,
              itemBuilder: (context, index) {
                final contact = emergencyContacts[index];
                return ListTile(
                  title: Text(contact.name),
                  subtitle: Text(contact.phoneNumber),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () => _removeContact(contact),
                  ),
                  onTap: () {
                    setState(() {
                      selectedContact = contact;
                      phoneNumber = contact.phoneNumber;
                    });
                    Navigator.of(context).pop();
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  void _showEnhancedSettingsDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('App Settings'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      title: const Text('Enable Shake Detection'),
                      value: _isShakeDetectionActive,
                      onChanged: (value) {
                        setState(() {
                          _isShakeDetectionActive = value;
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    const Text('Shake Sensitivity:'),
                    Slider(
                      value: _shakeThreshold,
                      min: 1.5,
                      max: 4.0,
                      divisions: 10,
                      label: _shakeThreshold.toStringAsFixed(1),
                      onChanged: (value) {
                        setState(() {
                          _shakeThreshold = value;
                        });
                      },
                    ),
                    const Divider(),
                    SwitchListTile(
                      title: const Text('Auto Call After Alert'),
                      subtitle: const Text('Automatically call emergency contact after sending alert'),
                      value: _autoCallEnabled,
                      onChanged: (value) {
                        setState(() {
                          _autoCallEnabled = value;
                        });
                      },
                    ),
                    if (_autoCallEnabled) ...[
                      const SizedBox(height: 10),
                      const Text('Call Delay (seconds):'),
                      Slider(
                        value: _callDelaySeconds.toDouble(),
                        min: 0,
                        max: 30,
                        divisions: 6,
                        label: '$_callDelaySeconds seconds',
                        onChanged: (value) {
                          setState(() {
                            _callDelaySeconds = value.toInt();
                          });
                        },
                      ),
                    ],
                    const Divider(),
                    SwitchListTile(
                      title: const Text('Cloud Logging'),
                      subtitle: const Text('Log panic events to the cloud for tracking'),
                      value: _cloudLoggingEnabled,
                      onChanged: (value) {
                        setState(() {
                          _cloudLoggingEnabled = value;
                        });
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () {
                    _saveSettings();
                    Navigator.of(context).pop();
                  },
                  child: const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: accentGold,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: Icon(Icons.security, color: primaryBlue, size: 24),
            ),
            const SizedBox(width: 12),
            const Text('The Guardian'),
          ],
        ),
        backgroundColor: primaryBlue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _showEnhancedSettingsDialog,
            tooltip: 'Settings',
          ),
          if (emergencyContacts.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.contacts),
              onPressed: _showContactManagementDialog,
              tooltip: 'Manage Contacts',
            ),
        ],
      ),
      backgroundColor: lightBlue,
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: ListView(
          children: [
            // Shake detection status indicator
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: _isShakeDetectionActive ? Colors.green.shade100 : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.vibration,
                    color: _isShakeDetectionActive ? Colors.green : Colors.grey,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _isShakeDetectionActive 
                      ? 'Shake detection: ACTIVE' 
                      : 'Shake detection: INACTIVE',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: _isShakeDetectionActive ? Colors.green : Colors.grey,
                    ),
                  ),
                ],
              ),
            ),
            
            // Auto call status indicator
            if (_autoCallEnabled)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: Colors.blue.shade100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.phone,
                    color: Colors.blue,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'Auto call: ACTIVE (${_callDelaySeconds}s delay)',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.blue,
                    ),
                  ),
                ],
              ),
            ),
            
            // Cloud logging status indicator
            if (_cloudLoggingEnabled)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: Colors.purple.shade100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.cloud,
                    color: Colors.purple,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'Cloud logging: ACTIVE',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.purple,
                    ),
                  ),
                ],
              ),
            ),
            
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: primaryBlue,
                shape: BoxShape.circle,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.security, size: 80, color: accentGold),
                  const SizedBox(height: 10),
                  const Text(
                    'THE GUARDIAN',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            
            const SizedBox(height: 20),
            
            Text(
              'Your First Line of Defence',
              style: TextStyle(
                fontSize: 16,
                color: primaryBlue,
                fontWeight: FontWeight.w500,
              ),
              textAlign: TextAlign.center,
            ),
            
            const SizedBox(height: 30),

            if (emergencyContacts.isNotEmpty) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Emergency Contacts (${emergencyContacts.length})',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: primaryBlue,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 60,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: emergencyContacts.length,
                          itemBuilder: (context, index) {
                            final contact = emergencyContacts[index];
                            final isSelected = selectedContact == contact;
                            
                            return GestureDetector(
                              onTap: () {
                                setState(() {
                                  selectedContact = contact;
                                  phoneNumber = contact.phoneNumber;
                                });
                              },
                              child: Container(
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: isSelected ? primaryBlue : Colors.white,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: primaryBlue),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      contact.name.split(' ').map((n) => n[0]).join(),
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: isSelected ? Colors.white : primaryBlue,
                                      ),
                                    ),
                                    Text(
                                      contact.phoneNumber.substring(contact.phoneNumber.length - 4),
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: isSelected ? Colors.white : primaryBlue,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],

            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  decoration: const InputDecoration(
                    labelText: 'Emergency Contact Number',
                    hintText: '+27 XXX XXX XXXX',
                    prefixIcon: Icon(Icons.phone),
                    border: InputBorder.none,
                  ),
                  keyboardType: TextInputType.phone,
                  onChanged: (value) {
                    setState(() {
                      phoneNumber = _formatSANumber(value);
                      selectedContact = null;
                    });
                  },
                ),
              ),
            ),

            const SizedBox(height: 16),

            ElevatedButton(
              onPressed: _addManualContact,
              child: const Text('Add to Emergency Contacts'),
            ),

            const SizedBox(height: 20),

            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: DropdownButtonFormField<String>(
                  value: selectedMessage,
                  items: emergencyMessages.map((String message) {
                    return DropdownMenuItem<String>(
                      value: message,
                      child: Text(message, style: const TextStyle(fontSize: 14)),
                    );
                  }).toList(),
                  onChanged: (String? newValue) {
                    setState(() {
                      selectedMessage = newValue!;
                    });
                  },
                  decoration: const InputDecoration(
                    labelText: 'Emergency Message',
                    border: InputBorder.none,
                    prefixIcon: Icon(Icons.message),
                  ),
                ),
              ),
            ),

            const SizedBox(height: 20),

            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  children: [
                    Text(
                      '📍 Current Location',
                      style: TextStyle(
                        fontWeight: FontWeight.bold, 
                        fontSize: 16,
                        color: primaryBlue,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (currentPosition != null) ...[
                      Text(currentAddress, textAlign: TextAlign.center),
                      const SizedBox(height: 10),
                      Text('Lat: ${currentPosition!.latitude.toStringAsFixed(6)}'),
                      Text('Lng: ${currentPosition!.longitude.toStringAsFixed(6)}'),
                    ] else 
                      const Text('Location not acquired', style: TextStyle(color: Colors.grey)),
                    const SizedBox(height: 10),
                    ElevatedButton(
                      onPressed: _getCurrentLocation,
                      child: const Text('Update My Location'),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            ElevatedButton(
              onPressed: isLoading ? null : _sendEmergencyAlert,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                minimumSize: const Size(double.infinity, 60),
                textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              child: isLoading
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.warning, size: 28),
                        SizedBox(width: 10),
                        Text('SEND EMERGENCY ALERT'),
                      ],
                    ),
            ),

            const SizedBox(height: 20),

            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: primaryBlue.withOpacity(0.3)),
              ),
              child: Text(
                statusMessage,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: primaryBlue,
                ),
              ),
            ),

            const SizedBox(height: 20),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '🇿🇦 South African Emergency Numbers:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: primaryBlue,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text('• Police: 10111'),
                    const Text('• Ambulance: 10177'),
                    const Text('• Cellphone Emergency: 112'),
                    const Text('• Crime Stop: 08600 10111'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class EmergencyContact {
  final String name;
  final String phoneNumber;

  EmergencyContact({required this.name, required this.phoneNumber});

  Map<String, dynamic> toJson() => {'name': name, 'phoneNumber': phoneNumber};

  factory EmergencyContact.fromJson(Map<String, dynamic> json) =>
      EmergencyContact(name: json['name'], phoneNumber: json['phoneNumber']);
}
