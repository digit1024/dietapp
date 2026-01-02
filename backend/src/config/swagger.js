import swaggerJsdoc from 'swagger-jsdoc';
import { PORT, API_PREFIX } from './constants.js';

const options = {
  definition: {
    openapi: '3.0.0',
    info: {
      title: 'Diet Tracker API',
      version: '1.0.0',
      description: 'A comprehensive REST API for tracking meals, calories, and macronutrients',
      contact: {
        name: 'API Support',
        email: 'support@dietapp.com'
      },
      license: {
        name: 'MIT',
        url: 'https://opensource.org/licenses/MIT'
      }
    },
    servers: [
      {
        url: `http://localhost:${PORT}${API_PREFIX}`,
        description: 'Development server'
      },
      {
        url: `https://api.dietapp.com${API_PREFIX}`,
        description: 'Production server'
      }
    ],
    tags: [
      {
        name: 'Meals',
        description: 'Meal management endpoints'
      },
      {
        name: 'Summary',
        description: 'Daily summary and statistics endpoints'
      },
      {
        name: 'Health',
        description: 'Health check endpoints'
      }
    ],
    components: {
      schemas: {
        Meal: {
          type: 'object',
          required: ['date', 'time', 'mealName', 'quantity', 'unit', 'calories'],
          properties: {
            id: {
              type: 'integer',
              description: 'Unique identifier for the meal',
              example: 1
            },
            date: {
              type: 'string',
              format: 'date',
              description: 'Date of the meal (YYYY-MM-DD)',
              example: '2024-01-15'
            },
            time: {
              type: 'string',
              format: 'time',
              description: 'Time of the meal (HH:MM:SS)',
              example: '08:30:00'
            },
            mealName: {
              type: 'string',
              description: 'Name of the meal',
              example: 'Scrambled Eggs with Whole Wheat Toast'
            },
            quantity: {
              type: 'number',
              format: 'float',
              description: 'Quantity of the meal (weight in grams when using recommended unit)',
              example: 150.0
            },
            unit: {
              type: 'string',
              description: 'Unit of measurement (RECOMMENDED: always use "grams" for consistency and accurate tracking)',
              example: 'grams'
            },
            calories: {
              type: 'integer',
              description: 'Calories in the meal',
              example: 300
            },
            protein: {
              type: 'number',
              format: 'float',
              description: 'Protein content in grams',
              example: 20.5
            },
            carbs: {
              type: 'number',
              format: 'float',
              description: 'Carbohydrate content in grams',
              example: 5.0
            },
            fat: {
              type: 'number',
              format: 'float',
              description: 'Fat content in grams',
              example: 22.0
            },
            fiber: {
              type: 'number',
              format: 'float',
              description: 'Fiber content in grams',
              example: 0.5
            },
            sugar: {
              type: 'number',
              format: 'float',
              description: 'Sugar content in grams',
              example: 1.0
            },
            notes: {
              type: 'string',
              description: 'Additional notes about the meal',
              example: 'Made with butter'
            },
            created_at: {
              type: 'string',
              format: 'date-time',
              description: 'Timestamp when the meal was created',
              example: '2024-01-15T08:30:00.000Z'
            }
          }
        },
        MealInput: {
          type: 'object',
          required: ['date', 'time', 'mealName', 'quantity', 'unit', 'calories'],
          properties: {
            date: {
              type: 'string',
              format: 'date',
              description: 'Date of the meal (YYYY-MM-DD)',
              example: '2024-01-15'
            },
            time: {
              type: 'string',
              format: 'time',
              description: 'Time of the meal (HH:MM:SS)',
              example: '08:30:00'
            },
            mealName: {
              type: 'string',
              description: 'Name of the meal',
              example: 'Scrambled Eggs with Whole Wheat Toast'
            },
            quantity: {
              type: 'number',
              format: 'float',
              description: 'Quantity of the meal (weight in grams when using recommended unit)',
              example: 150.0
            },
            unit: {
              type: 'string',
              description: 'Unit of measurement (RECOMMENDED: always use "grams" for consistency and accurate tracking)',
              example: 'grams'
            },
            calories: {
              type: 'integer',
              description: 'Calories in the meal',
              example: 300
            },
            protein: {
              type: 'number',
              format: 'float',
              description: 'Protein content in grams',
              example: 20.5
            },
            carbs: {
              type: 'number',
              format: 'float',
              description: 'Carbohydrate content in grams',
              example: 5.0
            },
            fat: {
              type: 'number',
              format: 'float',
              description: 'Fat content in grams',
              example: 22.0
            },
            fiber: {
              type: 'number',
              format: 'float',
              description: 'Fiber content in grams',
              example: 0.5
            },
            sugar: {
              type: 'number',
              format: 'float',
              description: 'Sugar content in grams',
              example: 1.0
            },
            notes: {
              type: 'string',
              description: 'Additional notes about the meal',
              example: 'Made with butter'
            }
          }
        },
        DailySummary: {
          type: 'object',
          properties: {
            date: {
              type: 'string',
              format: 'date',
              description: 'Date of the summary',
              example: '2024-01-15'
            },
            totalCalories: {
              type: 'integer',
              description: 'Total calories consumed',
              example: 2000
            },
            totalProtein: {
              type: 'number',
              format: 'float',
              description: 'Total protein in grams',
              example: 120.5
            },
            totalCarbs: {
              type: 'number',
              format: 'float',
              description: 'Total carbohydrates in grams',
              example: 250.0
            },
            totalFat: {
              type: 'number',
              format: 'float',
              description: 'Total fat in grams',
              example: 65.0
            },
            totalFiber: {
              type: 'number',
              format: 'float',
              description: 'Total fiber in grams',
              example: 30.0
            },
            totalSugar: {
              type: 'number',
              format: 'float',
              description: 'Total sugar in grams',
              example: 50.0
            },
            mealCount: {
              type: 'integer',
              description: 'Number of meals recorded',
              example: 4
            }
          }
        },
        SuccessResponse: {
          type: 'object',
          properties: {
            success: {
              type: 'boolean',
              example: true
            },
            data: {
              type: 'object'
            }
          }
        },
        ErrorResponse: {
          type: 'object',
          properties: {
            success: {
              type: 'boolean',
              example: false
            },
            error: {
              type: 'string',
              example: 'Error message'
            }
          }
        },
        MealListResponse: {
          type: 'object',
          properties: {
            success: {
              type: 'boolean',
              example: true
            },
            count: {
              type: 'integer',
              description: 'Number of meals in the current response',
              example: 10
            },
            data: {
              type: 'array',
              items: {
                $ref: '#/components/schemas/Meal'
              }
            },
            pagination: {
              oneOf: [
                {
                  $ref: '#/components/schemas/OffsetPagination'
                },
                {
                  $ref: '#/components/schemas/CursorPagination'
                }
              ],
              description: 'Pagination metadata (only present when pagination is used)'
            }
          }
        },
        OffsetPagination: {
          type: 'object',
          description: 'Offset-based pagination metadata (page/limit)',
          properties: {
            page: {
              type: 'integer',
              description: 'Current page number',
              example: 1
            },
            limit: {
              type: 'integer',
              description: 'Number of items per page',
              example: 20
            },
            total: {
              type: 'integer',
              description: 'Total number of items',
              example: 150
            },
            totalPages: {
              type: 'integer',
              description: 'Total number of pages',
              example: 8
            },
            hasNext: {
              type: 'boolean',
              description: 'Whether there is a next page',
              example: true
            },
            hasPrev: {
              type: 'boolean',
              description: 'Whether there is a previous page',
              example: false
            }
          }
        },
        CursorPagination: {
          type: 'object',
          description: 'Cursor-based pagination metadata (after/limit)',
          properties: {
            limit: {
              type: 'integer',
              description: 'Number of items per page',
              example: 20
            },
            hasNext: {
              type: 'boolean',
              description: 'Whether there is a next page',
              example: true
            },
            nextCursor: {
              type: 'integer',
              nullable: true,
              description: 'ID of the last item in current page (use as "after" parameter for next page)',
              example: 123
            }
          }
        }
      },
      responses: {
        NotFound: {
          description: 'Resource not found',
          content: {
            'application/json': {
              schema: {
                $ref: '#/components/schemas/ErrorResponse'
              },
              example: {
                success: false,
                error: 'Meal not found'
              }
            }
          }
        },
        BadRequest: {
          description: 'Invalid request data',
          content: {
            'application/json': {
              schema: {
                $ref: '#/components/schemas/ErrorResponse'
              },
              example: {
                success: false,
                error: 'Validation error message'
              }
            }
          }
        },
        InternalServerError: {
          description: 'Internal server error',
          content: {
            'application/json': {
              schema: {
                $ref: '#/components/schemas/ErrorResponse'
              },
              example: {
                success: false,
                error: 'Internal server error'
              }
            }
          }
        }
      }
    }
  },
  apis: [
    './src/routes/*.js',
    './src/app.js'
  ]
};

const swaggerSpec = swaggerJsdoc(options);

export default swaggerSpec;

