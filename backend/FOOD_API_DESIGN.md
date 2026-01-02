# 🍎 Food Data Central - REST API Design

## 📋 Overview

RESTful API endpoints for searching and retrieving food data from Food Data Central foundation foods database.

## 🎯 Design Principles

- **RESTful** - Follows REST conventions
- **Consistent** - Matches existing `/api/v1/meals` API style
- **Full-Text Search** - Fast search using SQLite FTS5
- **Pagination** - Supports both offset and cursor-based pagination
- **Filtering** - Nutrient filtering (calories range)

---

## 🔗 Base Path

All endpoints are under: `/api/v1/foods`

---

## 📡 API Endpoints

### 1. **Search Foods** (Full-Text Search)

```
GET /api/v1/foods/search?q={query}&category={category}&limit={limit}&page={page}
```

**Description:** Search foods by name, description, or category using full-text search.

**Query Parameters:**
- `q` (string, **required**) - Search query (e.g., "hummus", "chicken breast", "apple")
- `limit` (integer, optional) - Number of results per page (default: 20, max: 100)
- `page` (integer, optional) - Page number for offset-based pagination (default: 1)
- `minCalories` (integer, optional) - Minimum calories per 100g
- `maxCalories` (integer, optional) - Maximum calories per 100g

**Example Requests:**
```bash
# Simple search
GET /api/v1/foods/search?q=chicken

# Search with pagination
GET /api/v1/foods/search?q=bread&page=1&limit=10

# Search with calorie range
GET /api/v1/foods/search?q=protein&minCalories=100&maxCalories=300
```

**Response:**
```json
{
  "success": true,
  "count": 15,
  "data": [
    {
      "id": 1,
      "fdcId": 321358,
      "ndbNumber": 16158,
      "description": "Hummus, commercial",
      "foodCategory": "Legumes and Legume Products",
      "calories": 166.0,
      "protein": 7.9,
      "carbs": 14.3,
      "fat": 9.6,
      "foodPortions": [
        {
          "value": 2.0,
          "measureUnit": "tablespoon",
          "abbreviation": "tbsp",
          "gramWeight": 33.9
        }
      ]
    }
  ],
  "pagination": {
    "page": 1,
    "limit": 20,
    "total": 15,
    "totalPages": 1,
    "hasNext": false,
    "hasPrev": false
  }
}
```

**Response Fields (Summary):**
- `id` - Internal database ID
- `fdcId` - Food Data Central ID
- `ndbNumber` - NDB number
- `description` - Food name/description
- `foodCategory` - Category name
- `calories` - Calories per 100g
- `protein` - Protein (g) per 100g
- `carbs` - Carbohydrates (g) per 100g
- `fat` - Fat (g) per 100g
- `foodPortions` - Array of portion sizes (simplified)

---

### 2. **Get Food by ID**

```
GET /api/v1/foods/:id
```

**Description:** Get complete details for a specific food by internal database ID.

**Path Parameters:**
- `id` (integer, required) - Internal food ID

**Example Request:**
```bash
GET /api/v1/foods/42
```

**Response:**
```json
{
  "success": true,
  "data": {
    "id": 42,
    "fdcId": 321358,
    "ndbNumber": 16158,
    "description": "Hummus, commercial",
    "foodClass": "FinalFood",
    "foodCategory": "Legumes and Legume Products",
    "scientificName": null,
    "calories": 166.0,
    "protein": 7.9,
    "carbs": 14.3,
    "fat": 9.6,
    "allNutrients": [
      {
        "id": 2219707,
        "nutrient": {
          "id": 1120,
          "number": "334",
          "name": "Cryptoxanthin, beta",
          "unitName": "µg"
        },
        "amount": 3.0,
        "dataPoints": 1
      }
    ],
    "foodPortions": [
      {
        "id": 118804,
        "value": 2.0,
        "measureUnit": {
          "id": 1001,
          "name": "tablespoon",
          "abbreviation": "tbsp"
        },
        "gramWeight": 33.9
      }
    ],
    "nutrientConversionFactors": [
      {
        "type": ".CalorieConversionFactor",
        "proteinValue": 3.47,
        "fatValue": 8.37,
        "carbohydrateValue": 4.07
      }
    ],
    "publicationDate": "4/1/2019",
    "dataType": "Foundation"
  }
}
```

**Response Fields (Full):**
- All summary fields plus:
- `allNutrients` - Complete array of all nutrients (JSON parsed)
- `foodPortions` - Full portion details
- `nutrientConversionFactors` - Conversion factors
- `publicationDate` - Publication date
- `dataType` - Data type (always "Foundation" for this dataset)

---

## 🔍 Search Features

### Full-Text Search Syntax

The search uses SQLite FTS5, which supports:
- **Simple terms**: `chicken` - finds foods containing "chicken"
- **Multiple terms**: `chicken breast` - finds foods containing both words
- **OR operator**: `chicken OR turkey` - finds foods with either word
- **Phrase search**: `"chicken breast"` - exact phrase match
- **Prefix search**: `chick*` - finds words starting with "chick"

### Search Examples

```bash
# Find all chicken-related foods
GET /api/v1/foods/search?q=chicken

# Find chicken OR turkey
GET /api/v1/foods/search?q=chicken OR turkey

# Find exact phrase
GET /api/v1/foods/search?q="chicken breast"

# Find foods starting with "apple"
GET /api/v1/foods/search?q=apple*
```

---

## 📊 Response Formats

### Summary Format (List/Search endpoints)
- Essential fields only
- Fast response
- Suitable for autocomplete/search results

### Full Format (Detail endpoints)
- Complete food data
- All nutrients parsed from JSON
- Full portion information

---

## ⚠️ Error Responses

All endpoints follow the same error format:

```json
{
  "success": false,
  "error": "Error message here"
}
```

**HTTP Status Codes:**
- `200` - Success
- `400` - Bad Request (invalid parameters)
- `404` - Not Found (food not found)
- `500` - Internal Server Error

---

## 🎯 Use Cases

### 1. **Food Search (Autocomplete)**
```
GET /api/v1/foods/search?q=apple&limit=10
```
Use for: Search dropdown, autocomplete suggestions

### 2. **Food Details (Meal Entry)**
```
GET /api/v1/foods/42
```
Use for: Showing full food details when user selects a food

### 3. **Calorie Filtering**
```
GET /api/v1/foods/search?q=protein&minCalories=100&maxCalories=300
```
Use for: Finding foods within calorie ranges

---

## 🔗 Integration with Meal Model

When a user selects a food, you can:

1. **Search for food:**
   ```bash
   GET /api/v1/foods/search?q=hummus
   ```

2. **Get full details:**
   ```bash
   GET /api/v1/foods/42
   ```

3. **Calculate nutrients for portion:**
   - Use `foodPortions` to show available portion sizes
   - Calculate nutrients based on `gramWeight` and selected portion
   - Create meal entry with calculated values

4. **Store reference (optional):**
   - Add `foodId` or `fdcId` to Meal model
   - Or just store food name and calculate nutrients on entry

---

## 📝 Notes

- All nutrient values are **per 100g** (standard FDC format)
- Portion sizes are provided for convenience
- Full-text search is case-insensitive
- Search results are ordered by relevance (FTS5 rank)
- Pagination defaults: 20 items per page, max 100

