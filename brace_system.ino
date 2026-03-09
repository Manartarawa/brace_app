/*
 * Smart Medical Brace Monitoring System
 * Project: University Project for Children's Medical Brace
 * Components: Arduino Uno/Nano, Magnetic Reed Switch, HC-05/HC-06 Bluetooth Module
 */

#include <SoftwareSerial.h>

// Define Bluetooth Pins (RX, TX)
// Connect HC-05 TX to Pin 10, RX to Pin 11 (via voltage divider)
SoftwareSerial BTSerial(10, 11); 

// Define Sensor Pin
const int sensorPin = 2; 

int lastState = -1; 

void setup() {
  // Initialize Serial for debugging
  Serial.begin(9600);
  
  // Initialize Bluetooth Serial
  BTSerial.begin(9600);
  
  // Initialize Sensor Pin with Internal Pull-up resistor
  // Connect one side of the reed switch to Pin 2, the other to GND
  pinMode(sensorPin, INPUT_PULLUP);
  
  Serial.println("System Initialized. Waiting for sensor data...");
}

void loop() {
  // Read sensor value (LOW means magnets are touching = Brace Closed)
  int currentState = digitalRead(sensorPin);
  
  // Logic: 1 = brace closed, 0 = brace opened
  int mappedState = (currentState == LOW) ? 1 : 0;

  // Only send data if the state has changed to save power/bandwidth
  if (mappedState != lastState) {
    BTSerial.print(mappedState);
    
    // Debug output
    if (mappedState == 1) {
      Serial.println("Brace Status: CLOSED (1)");
    } else {
      Serial.println("Brace Status: OPENED (0)");
    }
    
    lastState = mappedState;
  }

  delay(500); // Check every 0.5 seconds
}
